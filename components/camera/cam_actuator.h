/* The DW9714 VCM autofocus configuration, based on the vendor camera HAL
 * dump (actuator_dump_set_info(), see tools/parse_actuator_dump.py):
 * 45 steps, 9 DAC codes per step, 10-bit DAC, vendor initial code 169.
 *
 * Extended on both ends: vendor codes stop at 169 (which on this module
 * focuses around ~2.5 m; far subjects need DAC down to 0) and 565
 * (~30 cm; closer subjects focus at codes 600-800).  Step 0 is DAC 0
 * (far), step 89 is DAC 801 (near); 9 codes/step keeps the vendor
 * precision. */
#ifndef CAM_ACTUATOR_H
#define CAM_ACTUATOR_H

#define ACT_TOTAL_STEPS 90
#define ACT_INITIAL_CODE 0
#define ACT_MACRO_BOUND 89
#define ACT_INF_BOUND 0
#define ACT_CODE_PER_STEP 9

#endif /* CAM_ACTUATOR_H */
