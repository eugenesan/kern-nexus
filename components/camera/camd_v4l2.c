/*
 * camd_v4l2.c -- V4L2/media-controller transport for camd on the
 * 6.16/7.3 kernels.  See camd_v4l2.h.  Pipeline setup mirrors
 * scripts/camtest.c (the proven hammerhead 6.16/7.3 recipe);
 * everything here is rear
 * camera only (csiphy0 path), binned or full by S_FMT size.
 */
#define _GNU_SOURCE
#include "camd_v4l2.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>
#include <dirent.h>
#include <limits.h>
#include <poll.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <stdarg.h>
#include <time.h>
#include <stdint.h>
/* Absolute paths: the kern build puts the simulator stub include dir
 * (esp_idf_stubs/include) ahead of the system dirs, and it carries a
 * minimal linux/videodev2.h for the video simulator that shadows the
 * real UAPI header.  Only that one header is stubbed, so nested
 * includes (<linux/types.h> etc.) still resolve to the system ones.
 * camd.c itself never sees these -- it uses the v4l2_caf.h shim. */
#include "/usr/arm-linux-gnueabihf/include/linux/media.h"
#include "/usr/arm-linux-gnueabihf/include/linux/videodev2.h"
#include <linux/media-bus-format.h>

/* <linux/v4l2-subdev.h> is unusable in the kern build: it pulls
 * <linux/v4l2-mediabus.h>, which includes <linux/videodev2.h> --
 * resolved to the simulator stub above, redefining every V4L2
 * struct.  Define the two structs this file needs locally instead,
 * byte-identical to the 6.16 UAPI (include/uapi/linux/v4l2-mediabus.h
 * and v4l2-subdev.h in the kernel tree). */
struct ml_v4l2_mbus_framefmt {
	__u32 width;
	__u32 height;
	__u32 code;
	__u32 field;
	__u32 colorspace;
	union {
		__u16 ycbcr_enc;
		__u16 hsv_enc;
	};
	__u16 quantization;
	__u16 xfer_func;
	__u16 flags;
	__u16 reserved[10];
};
struct ml_v4l2_subdev_format {
	__u32 which;
	__u32 pad;
	struct ml_v4l2_mbus_framefmt format;
	__u32 stream;
	__u32 reserved[7];
};
#define ML_VIDIOC_SUBDEV_S_FMT	_IOWR('V', 5, struct ml_v4l2_subdev_format)
#define ML_V4L2_SUBDEV_FORMAT_ACTIVE 1

#include "cam_actuator.h"

#define ML_MAX_BUFS 8

static int ml_mfd = -1;
static int ml_vfd = -1;
static int ml_sfd = -1;		/* sensor subdev (imx179 ctrls) */
static int ml_lfd = -1;		/* lens subdev (dw9714) */
static int ml_streaming;
static unsigned ml_w, ml_h, ml_stride;	/* packed bytes per row */
static void *ml_map[ML_MAX_BUFS];
static size_t ml_len[ML_MAX_BUFS];
static int ml_nbuf;
static unsigned char *ml_stage;		/* unpacked 8-bit Bayer */
static int ml_exp_cache = 2500, ml_gain_cache = 0xe0;
static int ml_act_step = 7;


static int ml_ioctl(const char *tag, int fd, unsigned long req, void *arg)
{
	int ret = ioctl(fd, req, arg);

	if (ret)
		fprintf(stderr, "[camd] %s: %s\n", tag, strerror(errno));
	return ret;
}

static int ml_find_sensor_subdev(char *out, size_t outsz)
{
	DIR *d = opendir("/sys/bus/i2c/devices/0-0010/video4linux");
	struct dirent *e;

	if (!d)
		return -1;
	while ((e = readdir(d))) {
		if (!strncmp(e->d_name, "v4l-subdev", 10)) {
			snprintf(out, outsz, "/dev/%s", e->d_name);
			closedir(d);
			return 0;
		}
	}
	closedir(d);
	return -1;
}

static int ml_open_media(void)
{
	static const char *hops[][2] = {
		{ "imx179 0-0010", "msm_csiphy0" },
		{ "msm_csiphy0", "msm_csid0" },
		{ "msm_csid0", "msm_ispif0" },
		{ "msm_ispif0", "msm_vfe0_rdi0" },
	};
	struct media_v2_topology topo;
	struct media_v2_entity *ents = NULL;
	struct media_v2_pad *pads = NULL;
	struct media_v2_link *links = NULL;
	struct media_v2_interface *intfs = NULL;
	unsigned h;
	int found_path = 0;

	ml_mfd = open("/dev/media0", O_RDWR);
	if (ml_mfd < 0) {
		fprintf(stderr, "[camd] open /dev/media0: %s\n",
			strerror(errno));
		return -1;
	}
	memset(&topo, 0, sizeof(topo));
	if (ml_ioctl("G_TOPOLOGY probe", ml_mfd, MEDIA_IOC_G_TOPOLOGY,
		     &topo) < 0)
		return -1;
	ents = calloc(topo.num_entities, sizeof(*ents));
	pads = calloc(topo.num_pads, sizeof(*pads));
	links = calloc(topo.num_links, sizeof(*links));
	intfs = calloc(topo.num_interfaces, sizeof(*intfs));
	topo.ptr_entities = (uintptr_t)ents;
	topo.ptr_pads = (uintptr_t)pads;
	topo.ptr_links = (uintptr_t)links;
	topo.ptr_interfaces = (uintptr_t)intfs;
	if (ml_ioctl("G_TOPOLOGY", ml_mfd, MEDIA_IOC_G_TOPOLOGY, &topo) < 0)
		goto out;

	for (h = 0; h < 4; h++) {
		unsigned i;

		for (i = 0; i < topo.num_links; i++) {
			struct media_link_desc desc;
			struct media_v2_link *l = &links[i];
			const char *sn = NULL, *dn = NULL;
			unsigned j;

			if (l->flags & MEDIA_LNK_FL_IMMUTABLE)
				continue;
			memset(&desc, 0, sizeof(desc));
			for (j = 0; j < topo.num_pads; j++) {
				if (pads[j].id == l->source_id) {
					desc.source.entity = pads[j].entity_id;
					desc.source.index = pads[j].index;
				}
				if (pads[j].id == l->sink_id) {
					desc.sink.entity = pads[j].entity_id;
					desc.sink.index = pads[j].index;
				}
			}
			for (j = 0; j < topo.num_entities; j++) {
				if (ents[j].id == desc.source.entity)
					sn = ents[j].name;
				if (ents[j].id == desc.sink.entity)
					dn = ents[j].name;
			}
			if (!sn || !dn || strcmp(sn, hops[h][0]) ||
			    strcmp(dn, hops[h][1]))
				continue;
			desc.flags = l->flags | MEDIA_LNK_FL_ENABLED;
			if (ioctl(ml_mfd, MEDIA_IOC_SETUP_LINK, &desc) == 0)
				found_path = 1;
			else
				fprintf(stderr, "[camd] link %s -> %s: %s\n",
					sn, dn, strerror(errno));
		}
	}
out:
	free(ents);
	free(pads);
	free(links);
	free(intfs);
	return found_path ? 0 : -1;
}

static void ml_propagate_fmt(int w, int h)
{
	int n;

	for (n = 0; n < 32; n++) {
		char p[32], lp[80];
		int fd, pad;

		snprintf(p, sizeof(p), "/dev/v4l-subdev%d", n);
		/* Skip the dw9714 lens subdev: opening it pre-stream
		 * triggers a resume walk against an unpowered chip
		 * (CCI timeouts). */
		snprintf(lp, sizeof(lp),
			 "/sys/bus/i2c/devices/0-000c/video4linux/v4l-subdev%d", n);
		if (access(lp, F_OK) == 0)
			continue;
		fd = open(p, O_RDWR);
		if (fd < 0)
			continue;
		for (pad = 0; pad < 4; pad++) {
			struct ml_v4l2_subdev_format f1;

			memset(&f1, 0, sizeof(f1));
			f1.pad = pad;
			f1.which = ML_V4L2_SUBDEV_FORMAT_ACTIVE;
			f1.format.width = w;
			f1.format.height = h;
			f1.format.code = MEDIA_BUS_FMT_SBGGR10_1X10;
			f1.format.field = V4L2_FIELD_NONE;
			ioctl(fd, ML_VIDIOC_SUBDEV_S_FMT, &f1);
		}
		close(fd);
	}
}

static int ml_open_video(int w, int h)
{
	char vdev[32];
	int i;

	for (i = 0; i < 8 && ml_vfd < 0; i++) {
		struct v4l2_fmtdesc fdsc;

		snprintf(vdev, sizeof(vdev), "/dev/video%d", i);
		ml_vfd = open(vdev, O_RDWR | O_NONBLOCK);
		if (ml_vfd < 0)
			continue;
		memset(&fdsc, 0, sizeof(fdsc));
		fdsc.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
		fdsc.index = 0;
		if (ioctl(ml_vfd, VIDIOC_ENUM_FMT, &fdsc) < 0) {
			close(ml_vfd);
			ml_vfd = -1;
		}
	}
	if (ml_vfd < 0) {
		fprintf(stderr, "[camd] no usable video node\n");
		return -1;
	}
	{
		struct v4l2_format vf;
		struct v4l2_requestbuffers rb;
		unsigned nplanes = 1;

		memset(&vf, 0, sizeof(vf));
		vf.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
		vf.fmt.pix_mp.width = w;
		vf.fmt.pix_mp.height = h;
		vf.fmt.pix_mp.pixelformat = V4L2_PIX_FMT_SBGGR10P;
		vf.fmt.pix_mp.field = V4L2_FIELD_NONE;
		vf.fmt.pix_mp.num_planes = 1;
		if (ml_ioctl("video S_FMT", ml_vfd, VIDIOC_S_FMT, &vf) < 0)
			return -1;
		if (vf.fmt.pix_mp.pixelformat != V4L2_PIX_FMT_SBGGR10P) {
			fprintf(stderr, "[camd] S_FMT negotiated %.4s, "
				"want SBGGR10P\n",
				(char *)&vf.fmt.pix_mp.pixelformat);
			return -1;
		}
		ml_stride = vf.fmt.pix_mp.plane_fmt[0].bytesperline;
		if (!ml_stride)
			ml_stride = vf.fmt.pix_mp.plane_fmt[0].sizeimage / h;

		memset(&rb, 0, sizeof(rb));
		rb.count = ML_MAX_BUFS;
		rb.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
		rb.memory = V4L2_MEMORY_MMAP;
		if (ml_ioctl("REQBUFS", ml_vfd, VIDIOC_REQBUFS, &rb) < 0 ||
		    rb.count == 0)
			return -1;
		ml_nbuf = rb.count > ML_MAX_BUFS ? ML_MAX_BUFS : rb.count;
		{
			unsigned b;

			for (b = 0; b < (unsigned)ml_nbuf; b++) {
				struct v4l2_buffer buf;
				struct v4l2_plane planes[VIDEO_MAX_PLANES];

				memset(planes, 0, sizeof(planes));
				memset(&buf, 0, sizeof(buf));
				buf.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
				buf.memory = V4L2_MEMORY_MMAP;
				buf.index = b;
				buf.length = nplanes;
				buf.m.planes = planes;
				if (ml_ioctl("QUERYBUF", ml_vfd,
					     VIDIOC_QUERYBUF, &buf) < 0)
					return -1;
				ml_len[b] = planes[0].length;
				ml_map[b] = mmap(NULL, planes[0].length,
						 PROT_READ | PROT_WRITE,
						 MAP_SHARED, ml_vfd,
						 planes[0].m.mem_offset);
				if (ml_map[b] == MAP_FAILED) {
					fprintf(stderr, "[camd] mmap %u: %s\n",
						b, strerror(errno));
					return -1;
				}
				memset(planes, 0, sizeof(planes));
				memset(&buf, 0, sizeof(buf));
				buf.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
				buf.memory = V4L2_MEMORY_MMAP;
				buf.index = b;
				buf.length = nplanes;
				buf.m.planes = planes;
				if (ml_ioctl("QBUF", ml_vfd, VIDIOC_QBUF,
					     &buf) < 0)
					return -1;
			}
		}
	}
	return 0;
}

int camd_v4l2_open(int width, int height)
{
	char sdev[64];
	struct ml_v4l2_subdev_format sfmt;
	enum v4l2_buf_type bt = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;

	if (ml_vfd >= 0)
		return 0;
	ml_w = width;
	ml_h = height;

	if (ml_open_media() < 0)
		return -1;

	if (ml_find_sensor_subdev(sdev, sizeof(sdev)) < 0) {
		fprintf(stderr, "[camd] sensor subdev (0-0010) not found\n");
		return -1;
	}
	ml_sfd = open(sdev, O_RDWR);
	if (ml_sfd < 0) {
		fprintf(stderr, "[camd] open %s: %s\n", sdev,
			strerror(errno));
		return -1;
	}
	memset(&sfmt, 0, sizeof(sfmt));
	sfmt.pad = 0;
	sfmt.which = ML_V4L2_SUBDEV_FORMAT_ACTIVE;
	sfmt.format.width = width;
	sfmt.format.height = height;
	sfmt.format.code = MEDIA_BUS_FMT_SBGGR10_1X10;
	sfmt.format.field = V4L2_FIELD_NONE;
	ioctl(ml_sfd, ML_VIDIOC_SUBDEV_S_FMT, &sfmt);

	ml_propagate_fmt(width, height);

	if (ml_open_video(width, height) < 0)
		return -1;

	camd_v4l2_read_exposure_gain(&ml_exp_cache, &ml_gain_cache);

	if (ml_ioctl("STREAMON", ml_vfd, VIDIOC_STREAMON, &bt) < 0) {
		/* One retry: a respawn after quiesce can hit a
		 * transient CCI timeout in the sensor's first
		 * register writes; a second attempt seconds
		 * later normally succeeds. */
		fprintf(stderr, "[camd] STREAMON retry\n");
		usleep(200000);
		ioctl(ml_vfd, VIDIOC_STREAMOFF, &bt);
		if (ml_ioctl("STREAMON", ml_vfd, VIDIOC_STREAMON, &bt) < 0)
			return -1;
	}
	ml_streaming = 1;
	fprintf(stderr, "[camd] streaming %dx%d stride=%u bufs=%d "
		"exp=0x%x gain=0x%x\n", width, height, ml_stride, ml_nbuf,
		ml_exp_cache, ml_gain_cache);
	return 0;
}

void camd_v4l2_close(void)
{
	enum v4l2_buf_type bt = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;

	if (ml_streaming && ml_vfd >= 0)
		ioctl(ml_vfd, VIDIOC_STREAMOFF, &bt);
	ml_streaming = 0;
}

int camd_v4l2_fd(void)
{
	return ml_vfd;
}

int camd_v4l2_sensor_fd(void)
{
	return ml_sfd;
}

int camd_v4l2_buf_count(void)
{
	return ml_nbuf;
}

void *camd_v4l2_buf_base(int index)
{
	if (index < 0 || index >= ml_nbuf)
		return NULL;
	return ml_map[index];
}

int camd_v4l2_dqbuf(int *index, unsigned *sequence, unsigned *bytesused,
		  uint64_t *ts_ns)
{
	struct v4l2_buffer buf;
	struct v4l2_plane planes[VIDEO_MAX_PLANES];

	memset(planes, 0, sizeof(planes));
	memset(&buf, 0, sizeof(buf));
	buf.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
	buf.memory = V4L2_MEMORY_MMAP;
	buf.length = 1;
	buf.m.planes = planes;
	if (ioctl(ml_vfd, VIDIOC_DQBUF, &buf) < 0)
		return -1;
	*index = (int)buf.index;
	*sequence = buf.sequence;
	*bytesused = planes[0].bytesused;
	if (ts_ns)
		*ts_ns = (uint64_t)buf.timestamp.tv_sec * 1000000000ULL +
			 (uint64_t)buf.timestamp.tv_usec * 1000ULL;
	return 0;
}

int camd_v4l2_qbuf(int index)
{
	struct v4l2_buffer buf;
	struct v4l2_plane planes[VIDEO_MAX_PLANES];

	memset(planes, 0, sizeof(planes));
	memset(&buf, 0, sizeof(buf));
	buf.type = V4L2_BUF_TYPE_VIDEO_CAPTURE_MPLANE;
	buf.memory = V4L2_MEMORY_MMAP;
	buf.index = index;
	buf.length = 1;
	buf.m.planes = planes;
	return ioctl(ml_vfd, VIDIOC_QBUF, &buf);
}

unsigned char *camd_v4l2_unpack8(int index)
{
	unsigned char *src;
	unsigned x, y;

	if (index < 0 || index >= ml_nbuf)
		return NULL;
	if (!ml_stage)
		ml_stage = malloc((size_t)ml_w * ml_h);
	if (!ml_stage)
		return NULL;
	src = (unsigned char *)ml_map[index];
	{
		/* vb2 buffers are uncached: byte loads run at ~15MB/s
		 * (measured ~800ms for a 10MB frame).  memcpy first
		 * (wide loads, ~250MB/s), then unpack from cache. */
		static unsigned char *raw_stage;

		if (!raw_stage)
			raw_stage = malloc((size_t)ml_stride * ml_h);
		if (!raw_stage)
			return NULL;
		memcpy(raw_stage, src, (size_t)ml_stride * ml_h);
		src = raw_stage;
	}
	{
		/* ISP-style scale LUT: black-subtract + soft shoulder.
		 * The parent AE law targets p95=180 on ISP-tonemapped
		 * luma; raw >>2 at defaults (exp 2500, gain 224)
		 * measures p95~72.  A linear x3 lands defaults at
		 * ~180 but pegs every brighter raw value at 255:
		 * bright areas saturate (mean=255, clipped_pct high),
		 * AE slashes exposure to the floor, the frame goes
		 * black, AE ramps back — an endless limit cycle.
		 * The exponential shoulder below keeps the same
		 * calibration at defaults (v=72 -> ~182) while
		 * highlights asymptote (~241 at v=150, ~253 at 255)
		 * instead of pegging (asymptote 240, below AE's
		 * saturation threshold), restoring the proportional
		 * AE response the ISP tonemap gave the old law.
		 * LUT keeps the 8M-pixel unpack branch-free. */
		static unsigned char lut[256];
		static int lut_init;

		if (!lut_init) {
			int i, acc = 0;

			for (i = 0; i < 256; i++) {
				if (i > 12)
					acc += (240 - acc + 47) / 48;
				lut[i] = (unsigned char)acc;
			}
			lut_init = 1;
		}
		for (y = 0; y < ml_h; y++) {
			unsigned char *row = src + (size_t)y * ml_stride;
			unsigned char *o = ml_stage + (size_t)y * ml_w;

			for (x = 0; x + 3 < ml_w; x += 4) {
				unsigned char *g = row + x * 5 / 4;

				/* g[i] holds bits [9:2] of pixel i. */
				o[x + 0] = lut[g[0]];
				o[x + 1] = lut[g[1]];
				o[x + 2] = lut[g[2]];
				o[x + 3] = lut[g[3]];
			}
		}
	}
	return ml_stage;
}

int camd_v4l2_set_exposure_gain(int exp, int gain)
{
	struct v4l2_control c;
	int rc = 0;

	if (ml_sfd < 0)
		return -1;
	memset(&c, 0, sizeof(c));
	c.id = V4L2_CID_EXPOSURE;
	c.value = exp;
	if (ioctl(ml_sfd, VIDIOC_S_CTRL, &c) < 0)
		rc = -1;
	else
		ml_exp_cache = exp;
	memset(&c, 0, sizeof(c));
	c.id = V4L2_CID_ANALOGUE_GAIN;
	c.value = gain;
	if (ioctl(ml_sfd, VIDIOC_S_CTRL, &c) < 0)
		rc = -1;
	else
		ml_gain_cache = gain;
	return rc;
}

int camd_v4l2_read_exposure_gain(int *exp, int *gain)
{
	struct v4l2_control c;

	if (ml_sfd >= 0) {
		memset(&c, 0, sizeof(c));
		c.id = V4L2_CID_EXPOSURE;
		if (ioctl(ml_sfd, VIDIOC_G_CTRL, &c) == 0)
			ml_exp_cache = c.value;
		memset(&c, 0, sizeof(c));
		c.id = V4L2_CID_ANALOGUE_GAIN;
		if (ioctl(ml_sfd, VIDIOC_G_CTRL, &c) == 0)
			ml_gain_cache = c.value;
	}
	if (exp)
		*exp = ml_exp_cache;
	if (gain)
		*gain = ml_gain_cache;
	return 0;
}

static int ml_act_code(int step)
{
	int code;

	if (step < 0)
		step = 0;
	if (step >= ACT_TOTAL_STEPS)
		step = ACT_TOTAL_STEPS - 1;
	code = ACT_INITIAL_CODE + step * ACT_CODE_PER_STEP;
	if (code < 0)
		code = 0;
	if (code > 1023)
		code = 1023;
	return code;
}

static int ml_open_lens(void)
{
	DIR *d;
	struct dirent *e;

	if (ml_lfd >= 0)
		return 0;
	d = opendir("/sys/class/video4linux");
	if (!d)
		return -1;
	while ((e = readdir(d)) != NULL) {
		char path[128], name[64];
		FILE *f;
		int fd;

		if (strncmp(e->d_name, "v4l-subdev", 10))
			continue;
		snprintf(path, sizeof(path), "/sys/class/video4linux/%s/name",
			 e->d_name);
		f = fopen(path, "r");
		if (!f)
			continue;
		if (!fgets(name, sizeof(name), f)) {
			fclose(f);
			continue;
		}
		fclose(f);
		if (strncmp(name, "dw9714", 6))
			continue;
		snprintf(path, sizeof(path), "/dev/%s", e->d_name);
		fd = open(path, O_RDWR);
		if (fd < 0)
			continue;
		ml_lfd = fd;
		fprintf(stderr, "[camd] lens %s opened\n", path);
		closedir(d);
		return 0;
	}
	closedir(d);
	return -1;
}

int camd_v4l2_actuator_init(int step)
{
	/* Lazy: do not touch the chip before streaming (it is
	 * unpowered then).  Record the parked step only. */
	(void)step;
	return 0;
}

int camd_v4l2_actuator_move(int step)
{
	struct v4l2_control c;

	if (ml_open_lens() < 0)
		return -1;
	{
		memset(&c, 0, sizeof(c));
		c.id = V4L2_CID_FOCUS_ABSOLUTE;
		c.value = ml_act_code(step);
		if (ioctl(ml_lfd, VIDIOC_S_CTRL, &c) < 0) {
		fprintf(stderr, "[camd] FOCUS_ABSOLUTE(%d): %s\n",
			c.value, strerror(errno));
		return -1;
	}
		;
	}
	ml_act_step = step;
	return 0;
}
