/* The DW9714 VCM autofocus configuration, captured from the vendor camera
 * HAL with actuator_dump_set_info() (see tools/parse_actuator_dump.py).
 *
 *   45 steps from infinity (0) to macro (44), 9 DAC codes per step,
 *   10-bit DAC, initial code 169.
 */
#ifndef CAM_ACTUATOR_H
#define CAM_ACTUATOR_H

/* Extended beyond the vendor 45 steps for close-range work:
 * the vendor macro bound (code 565) is not reached until
 * ~30 cm; closer subjects (15-20 cm) focus at codes 600-800.
 * The sweep logic uses ACT_TOTAL_STEPS as its end stop. */
#define ACT_TOTAL_STEPS 72
#define ACT_INITIAL_CODE 169
#define ACT_MACRO_BOUND 71
#define ACT_INF_BOUND 0
#define ACT_CODE_PER_STEP 9

#endif /* CAM_ACTUATOR_H */
