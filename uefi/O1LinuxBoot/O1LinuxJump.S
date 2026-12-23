// SPDX-License-Identifier: BSD-2-Clause-Patent

#include <AsmMacroLib.h>

// VOID EFIAPI O1JumpToLinux (IN UINT64 FdtPa, IN UINT64 KernelEntry);
// Preconditions:
//   - ExitBootServices() succeeded
//   - Interrupts disabled, payload ranges cleaned/invalidated to PoC
//   - Running in 1:1 identity-mapped RAM
//
// Full ARMv8/v9 (FEAT_CCIDX-aware) Set/Way DC CISW clean+invalidate is run
// BEFORE and AFTER clearing SCTLR.M/C so zero dirty UEFI cache lines survive
// in CPU0 L1/L2/L3 to corrupt Linux RAM after Linux re-enables MMU/caches.
ASM_FUNC(O1JumpToLinux)
  msr   daifset, #0xf
  msr   cntp_ctl_el0, xzr
  msr   cntv_ctl_el0, xzr
  isb

  mov   x19, x0
  mov   x20, x1

  // Pass 1: clean+invalidate all data cache levels up to LoC while C=1
  bl    L_clean_inv_dcache

  mrs   x2, CurrentEL
  cmp   x2, #8
  b.eq  2f

  mrs   x3, sctlr_el1
  bic   x3, x3, #(1 << 0)
  bic   x3, x3, #(1 << 2)
  msr   sctlr_el1, x3
  dsb   sy
  isb
  // Pass 2: drain any cache lines speculatively allocated before C=0 took effect
  bl    L_clean_inv_dcache
  tlbi  vmalle1
  b     3f

2:
  msr   cnthp_ctl_el2, xzr
  mrs   x3, sctlr_el2
  bic   x3, x3, #(1 << 0)
  bic   x3, x3, #(1 << 2)
  msr   sctlr_el2, x3
  dsb   sy
  isb
  bl    L_clean_inv_dcache
  tlbi  alle2

3:
  ic    iallu
  dsb   sy
  isb

  mov   x0, x19
  mov   x1, xzr
  mov   x2, xzr
  mov   x3, xzr
  br    x20

// Leaf helper: Clean & Invalidate all data/unified cache levels < LoC by Set/Way.
// Uses only x0..x15 (zero stack access, safe with MMU/DCache off).
// Supports both ARMv8.0 CCSIDR_EL1 and ARMv8.3+/v9 FEAT_CCIDX CCSIDR_EL1.
L_clean_inv_dcache:
  dsb   sy
  mrs   x10, s3_0_c0_c7_2         // ID_AA64MMFR2_EL1
  ubfx  x10, x10, #20, #4         // CCIDX field (1 => 64-bit CCSIDR_EL1)
  mrs   x0, clidr_el1
  ubfx  x3, x0, #24, #3           // LoC (0..7)
  cbz   x3, 9f
  lsl   x3, x3, #1                // LoC * 2
  mov   x4, #0                    // level * 2 (CSSELR_EL1[3:1])

4:
  add   x5, x4, x4, lsr #1        // level * 3
  lsr   x6, x0, x5
  and   x6, x6, #7                // Ctype
  cmp   x6, #2                    // < 2 => no data/unified cache
  b.lt  8f

  msr   csselr_el1, x4
  isb
  mrs   x6, ccsidr_el1
  and   x7, x6, #7
  add   x7, x7, #4                // log2(line_size_bytes)

  cmp   x10, #1
  b.eq  5f
  ubfx  x8, x6, #3, #10           // non-CCIDX: max_way = [12:3]
  ubfx  x9, x6, #13, #15          // non-CCIDX: max_set = [27:13]
  b     6f
5:
  ubfx  x8, x6, #3, #21           // FEAT_CCIDX: max_way = [23:3]
  ubfx  x9, x6, #32, #24          // FEAT_CCIDX: max_set = [55:32]
6:
  clz   w11, w8                   // way_shift = clz32(max_way)
  mov   x12, x8                   // way = max_way .. 0
7:
  mov   x13, x9                   // set = max_set .. 0
71:
  lsl   x14, x12, x11             // way << way_shift
  orr   x14, x14, x4              // | (level << 1)
  lsl   x15, x13, x7              // set << log2(line_size)
  orr   x14, x14, x15
  dc    cisw, x14
  subs  x13, x13, #1
  b.ge  71b
  subs  x12, x12, #1
  b.ge  7b

8:
  add   x4, x4, #2
  cmp   x4, x3
  b.lt  4b

9:
  msr   csselr_el1, xzr
  dsb   sy
  isb
  ret
