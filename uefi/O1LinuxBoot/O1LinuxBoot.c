// SPDX-License-Identifier: BSD-2-Clause-Patent
/*
 * O1LinuxBoot.c — Standalone Linux ARM64 Direct Boot Application for XRING O1 (jinghu) by ayyy.
 *
 * Loads \LINUX\Image, optional initramfs.img, and cmdline.txt
 * from any FAT32 SimpleFileSystem (ESP), inherits ABL LiveFDT, skips Windows ACPI/EBS hooks
 * via O1_SKIP_WIN_EBS_MAGIC, and jumps directly to the ARM64 Linux kernel.
 */

#include <Uefi.h>
#include <Guid/Fdt.h>
#include <Guid/FileInfo.h>
#include <Library/ArmLib.h>
#include <Library/BaseLib.h>
#include <Library/BaseMemoryLib.h>
#include <Library/CacheMaintenanceLib.h>
#include <Library/DebugLib.h>
#include <Library/FdtLib.h>
#include <Library/IoLib.h>
#include <Library/MemoryAllocationLib.h>
#include <Library/PrintLib.h>
#include <Library/UefiBootServicesTableLib.h>
#include <Library/UefiLib.h>
#include <Protocol/GraphicsOutput.h>
#include <Protocol/SimpleFileSystem.h>
#include <Protocol/SimpleTextIn.h>

#define O1_SKIP_WIN_EBS_ADDR    0x100480010ULL
#define O1_SKIP_WIN_EBS_MAGIC   0x4F31414E44524F49ULL /* "O1ANDROI" */
#define O1_WDT_CR_ADDR          0x0EC00C000ULL
#define O1_WDT_TORR_ADDR        0x0EC00C004ULL
#define O1_WDT_CRR_ADDR         0x0EC00C00CULL
#define O1_WDT_FEED_VAL         0x76U
#define O1_PSTORE_BASE          0x0A0000000ULL
#define O1_PSTORE_LINUX_SIZE    0x000C0000U

/* Stock ABL physical load addresses (XHEE EL2 Stage-1 maps kernel RAM < 0x08000000) */
#define O1_ABL_KERNEL_BASE      0x000200000ULL
#define O1_ABL_KERNEL_LIMIT     0x008000000ULL
#define O1_ABL_FDT_BASE         0x008200000ULL
#define O1_ABL_FDT_LIMIT        0x008400000ULL
#define O1_ABL_INITRD_BASE      0x00A200000ULL
#define O1_ABL_INITRD_LIMIT     0x00C000000ULL

#define ARM64_IMAGE_MAGIC       0x644D5241U /* "ARM\x64" */
#define LINUX_KERNEL_PATH       L"\\LINUX\\Image"
#define LINUX_INITRD_PATH       L"\\LINUX\\initramfs.img"
#define LINUX_CMDLINE_PATH      L"\\LINUX\\cmdline.txt"

#define DEFAULT_LINUX_CMDLINE \
  "root=LABEL=LINUX rootwait rw console=tty0 loglevel=7 ignore_loglevel " \
  "earlycon clk_ignore_unused pd_ignore_unused"

VOID
EFIAPI
O1JumpToLinux (
  IN UINT64  FdtPa,
  IN UINT64  KernelEntry
  );

typedef struct {
  UINT32  Code0;
  UINT32  Code1;
  UINT64  TextOffset;
  UINT64  ImageSize;
  UINT64  Flags;
  UINT64  Res2;
  UINT64  Res3;
  UINT64  Res4;
  UINT32  Magic;
  UINT32  Res5;
} ARM64_KERNEL_HEADER;

STATIC
VOID
FeedWatchdog (
  VOID
  )
{
  MmioWrite32 (O1_WDT_CRR_ADDR, O1_WDT_FEED_VAL);
}

STATIC
VOID
PauseBeforeReturn (
  VOID
  )
{
  EFI_INPUT_KEY  Key;
  UINTN          Tick;

  Print (L"\nPress any key to return to boot menu...\n");
  for (Tick = 0; Tick < 200; Tick++) {
    FeedWatchdog ();
    if ((gST->ConIn != NULL) && !EFI_ERROR (gST->ConIn->ReadKeyStroke (gST->ConIn, &Key))) {
      break;
    }
    gBS->Stall (50000);
  }
}

STATIC
EFI_STATUS
GetFileSize (
  IN  EFI_FILE_PROTOCOL  *File,
  OUT UINT64             *OutSize
  )
{
  EFI_STATUS     Status;
  EFI_FILE_INFO  *Info;
  UINTN          InfoSize;

  InfoSize = sizeof (EFI_FILE_INFO) + 256;
  Info     = AllocateZeroPool (InfoSize);
  if (Info == NULL) {
    return EFI_OUT_OF_RESOURCES;
  }

  Status = File->GetInfo (File, &gEfiFileInfoGuid, &InfoSize, Info);
  if (Status == EFI_BUFFER_TOO_SMALL) {
    FreePool (Info);
    Info = AllocateZeroPool (InfoSize);
    if (Info == NULL) {
      return EFI_OUT_OF_RESOURCES;
    }
    Status = File->GetInfo (File, &gEfiFileInfoGuid, &InfoSize, Info);
  }

  if (!EFI_ERROR (Status)) {
    *OutSize = Info->FileSize;
  }
  FreePool (Info);
  return Status;
}

STATIC
EFI_STATUS
ReadFileToBuffer (
  IN  EFI_FILE_PROTOCOL  *Root,
  IN  CONST CHAR16       *Path,
  OUT VOID               *DestBuf,
  IN  UINT64             MaxBytes,
  OUT UINT64             *OutBytes
  )
{
  EFI_STATUS         Status;
  EFI_FILE_PROTOCOL  *File = NULL;
  UINT64             FileSize = 0;
  UINT64             Offset = 0;

  Status = Root->Open (Root, &File, (CHAR16 *)Path, EFI_FILE_MODE_READ, 0);
  if (EFI_ERROR (Status)) {
    return Status;
  }

  Status = GetFileSize (File, &FileSize);
  if (EFI_ERROR (Status)) {
    File->Close (File);
    return Status;
  }

  if ((FileSize == 0) || (FileSize > MaxBytes)) {
    File->Close (File);
    return EFI_BAD_BUFFER_SIZE;
  }

  while (Offset < FileSize) {
    UINTN  Chunk = (UINTN)((FileSize - Offset > (4U * 1024U * 1024U)) ? (4U * 1024U * 1024U) : (FileSize - Offset));
    FeedWatchdog ();
    Status = File->Read (File, &Chunk, (UINT8 *)DestBuf + Offset);
    if (EFI_ERROR (Status) || (Chunk == 0)) {
      File->Close (File);
      return EFI_ERROR (Status) ? Status : EFI_DEVICE_ERROR;
    }
    Offset += Chunk;
  }

  File->Close (File);
  *OutBytes = FileSize;
  return EFI_SUCCESS;
}

STATIC
VOID
ConnectAllControllers (
  VOID
  )
{
  EFI_STATUS  Status;
  EFI_HANDLE  *Handles = NULL;
  UINTN       HandleCount = 0;
  UINTN       Idx;

  Status = gBS->LocateHandleBuffer (
                  AllHandles,
                  NULL,
                  NULL,
                  &HandleCount,
                  &Handles
                  );
  if (EFI_ERROR (Status) || (Handles == NULL)) {
    return;
  }

  for (Idx = 0; Idx < HandleCount; Idx++) {
    FeedWatchdog ();
    gBS->ConnectController (Handles[Idx], NULL, NULL, TRUE);
  }

  FreePool (Handles);
}

STATIC
EFI_STATUS
FindLinuxVolume (
  OUT EFI_FILE_PROTOCOL  **OutRoot
  )
{
  EFI_STATUS                       Status;
  EFI_HANDLE                       *Handles = NULL;
  UINTN                            HandleCount = 0;
  UINTN                            Idx;
  EFI_SIMPLE_FILE_SYSTEM_PROTOCOL  *Fs;
  EFI_FILE_PROTOCOL                *Root;
  EFI_FILE_PROTOCOL                *Probe;

  ConnectAllControllers ();

  Status = gBS->LocateHandleBuffer (
                  ByProtocol,
                  &gEfiSimpleFileSystemProtocolGuid,
                  NULL,
                  &HandleCount,
                  &Handles
                  );
  Print (L"  Found %u SimpleFileSystem volume(s).\n", HandleCount);
  if (EFI_ERROR (Status) || (HandleCount == 0)) {
    return EFI_NOT_FOUND;
  }

  for (Idx = 0; Idx < HandleCount; Idx++) {
      FeedWatchdog ();
      Status = gBS->HandleProtocol (Handles[Idx], &gEfiSimpleFileSystemProtocolGuid, (VOID **)&Fs);
      if (EFI_ERROR (Status) || (Fs == NULL)) {
        continue;
      }
      Root = NULL;
      if (EFI_ERROR (Fs->OpenVolume (Fs, &Root)) || (Root == NULL)) {
        continue;
      }
      Probe = NULL;
      if (!EFI_ERROR (Root->Open (Root, &Probe, (CHAR16 *)LINUX_KERNEL_PATH, EFI_FILE_MODE_READ, 0))) {
        Probe->Close (Probe);
        FreePool (Handles);
      *OutRoot = Root;
      return EFI_SUCCESS;
    }
    Root->Close (Root);
  }

  FreePool (Handles);
  return EFI_NOT_FOUND;
}

EFI_STATUS
EFIAPI
O1LinuxBootMain (
  IN EFI_HANDLE        ImageHandle,
  IN EFI_SYSTEM_TABLE  *SystemTable
  )
{
  EFI_STATUS           Status;
  EFI_FILE_PROTOCOL    *Root = NULL;
  CONST CHAR16         *KernelPath;
  CONST CHAR16         *InitrdPath;
  CONST CHAR16         *CmdlinePath;
  VOID                 *LiveFdt = NULL;
  ARM64_KERNEL_HEADER  *Hdr;
  UINT64               KernelBytes = 0;
  UINT64               InitrdBytes = 0;
  UINT64               CmdBytes = 0;
  UINT64               TextOffset;
  UINT64               ImageSize;
  UINT64               KernelEntry;
  UINT64               NewFdtBase = O1_ABL_FDT_BASE;
  UINTN                NewFdtCap;
  INT32                ChosenOff;
  UINT64               BeStart;
  UINT64               BeEnd;
  CHAR8                CmdlineBuf[2048];
  UINTN                Idx;
  UINTN                Retry;
  EFI_MEMORY_DESCRIPTOR *MemMap = NULL;
  UINTN                MemMapSize = 0;
  UINTN                MapKey = 0;
  UINTN                DescSize = 0;
  UINT32               DescVer = 0;

  FeedWatchdog ();
  Print (L"\n=== O1LinuxBoot: Jinghu Linux ARM64 Direct Loader (by ayyy) ===\n");

  Status = EfiGetSystemConfigurationTable (&gFdtTableGuid, &LiveFdt);
  if (EFI_ERROR (Status) || (LiveFdt == NULL) || (FdtCheckHeader (LiveFdt) != 0)) {
    Print (L"[ERR] LiveFDT not found in UEFI ConfigurationTable (%r)\n", Status);
    PauseBeforeReturn ();
    return EFI_NOT_FOUND;
  }

  Print (L"[1/5] Scanning ESP volumes for %s...\n", LINUX_KERNEL_PATH);
  Status = FindLinuxVolume (&Root);
  if (EFI_ERROR (Status) || (Root == NULL)) {
    Print (L"[ERR] %s not found on any FAT32 volume.\n", LINUX_KERNEL_PATH);
    Print (L"      Place Image + initramfs.img + cmdline.txt in ESP:\\LINUX\\\n");
    PauseBeforeReturn ();
    return EFI_NOT_FOUND;
  }

  KernelPath  = LINUX_KERNEL_PATH;
  InitrdPath  = LINUX_INITRD_PATH;
  CmdlinePath = LINUX_CMDLINE_PATH;

  Print (L"[2/5] Loading %s -> 0x%lx...\n", KernelPath, O1_ABL_KERNEL_BASE);
  Status = ReadFileToBuffer (
             Root,
             KernelPath,
             (VOID *)(UINTN)O1_ABL_KERNEL_BASE,
             O1_ABL_KERNEL_LIMIT - O1_ABL_KERNEL_BASE,
             &KernelBytes
             );
  if (EFI_ERROR (Status)) {
    Print (L"[ERR] Failed to read %s (%r)\n", KernelPath, Status);
    goto Fail;
  }

  Hdr = (ARM64_KERNEL_HEADER *)(UINTN)O1_ABL_KERNEL_BASE;
  if (Hdr->Magic != ARM64_IMAGE_MAGIC) {
    Print (L"[ERR] Invalid ARM64 Image magic: 0x%08x\n", Hdr->Magic);
    Status = EFI_LOAD_ERROR;
    goto Fail;
  }

  TextOffset  = Hdr->TextOffset;
  ImageSize   = (Hdr->ImageSize != 0) ? Hdr->ImageSize : KernelBytes;
  KernelEntry = O1_ABL_KERNEL_BASE;
  if ((TextOffset != 0) && ((O1_ABL_KERNEL_BASE & 0x1FFFFFULL) != TextOffset)) {
    /* Re-align if Image requests a non-zero text_offset within 2MB */
    UINT64  AlignedEntry = (O1_ABL_KERNEL_BASE & ~0x1FFFFFULL) + TextOffset;
    if (AlignedEntry < O1_ABL_KERNEL_BASE) {
      AlignedEntry += 0x200000ULL;
    }
    if (AlignedEntry + KernelBytes <= O1_ABL_KERNEL_LIMIT) {
      CopyMem ((VOID *)(UINTN)AlignedEntry, (VOID *)(UINTN)O1_ABL_KERNEL_BASE, (UINTN)KernelBytes);
      KernelEntry = AlignedEntry;
    }
  }
  if ((ImageSize > KernelBytes) && (KernelEntry + ImageSize <= O1_ABL_KERNEL_LIMIT)) {
    ZeroMem ((VOID *)(UINTN)(KernelEntry + KernelBytes), (UINTN)(ImageSize - KernelBytes));
  }
  Print (L"      Kernel: %lu bytes, entry=0x%lx, image_size=0x%lx\n", KernelBytes, KernelEntry, ImageSize);

  Print (L"[3/5] Loading optional %s & %s...\n", InitrdPath, CmdlinePath);
  Status = ReadFileToBuffer (
             Root,
             InitrdPath,
             (VOID *)(UINTN)O1_ABL_INITRD_BASE,
             O1_ABL_INITRD_LIMIT - O1_ABL_INITRD_BASE,
             &InitrdBytes
             );
  if (!EFI_ERROR (Status)) {
    Print (L"      Initrd: %lu bytes @ 0x%lx\n", InitrdBytes, O1_ABL_INITRD_BASE);
  } else {
    InitrdBytes = 0;
    Print (L"      Initrd: none (%r)\n", Status);
  }

  ZeroMem (CmdlineBuf, sizeof (CmdlineBuf));
  Status = ReadFileToBuffer (Root, CmdlinePath, CmdlineBuf, sizeof (CmdlineBuf) - 1, &CmdBytes);
  if (!EFI_ERROR (Status) && (CmdBytes > 0)) {
    for (Idx = 0; Idx < (UINTN)CmdBytes; Idx++) {
      if ((CmdlineBuf[Idx] == '\r') || (CmdlineBuf[Idx] == '\n')) {
        CmdlineBuf[Idx] = ' ';
      }
    }
    CmdlineBuf[CmdBytes] = '\0';
  } else {
    AsciiStrCpyS (CmdlineBuf, sizeof (CmdlineBuf), DEFAULT_LINUX_CMDLINE);
  }
  Print (L"      Cmdline: %a\n", CmdlineBuf);

  Root->Close (Root);
  Root = NULL;

  Print (L"[4/5] Preparing LiveFDT @ 0x%lx...\n", NewFdtBase);
  NewFdtCap = (UINTN)FdtTotalSize (LiveFdt) + (64U * 1024U);
  if ((UINT64)NewFdtCap > (O1_ABL_FDT_LIMIT - O1_ABL_FDT_BASE)) {
    Print (L"[ERR] LiveFDT too large (%u bytes)\n", (UINT32)NewFdtCap);
    Status = EFI_BUFFER_TOO_SMALL;
    goto Fail;
  }
  if (((UINT64)(UINTN)LiveFdt >= 0x008000000ULL) && ((UINT64)(UINTN)LiveFdt < O1_ABL_FDT_LIMIT)) {
    VOID  *TmpFdt = AllocateCopyPool ((UINTN)FdtTotalSize (LiveFdt), LiveFdt);
    if (TmpFdt == NULL) {
      Status = EFI_OUT_OF_RESOURCES;
      goto Fail;
    }
    LiveFdt = TmpFdt;
  }
  if (FdtOpenInto (LiveFdt, (VOID *)(UINTN)NewFdtBase, (INT32)NewFdtCap) != 0) {
    Print (L"[ERR] FdtOpenInto failed\n");
    Status = EFI_LOAD_ERROR;
    goto Fail;
  }

  ChosenOff = FdtSubnodeOffset ((VOID *)(UINTN)NewFdtBase, 0, "chosen");
  if (ChosenOff < 0) {
    ChosenOff = FdtAddSubnode ((VOID *)(UINTN)NewFdtBase, 0, "chosen");
  }
  if (ChosenOff < 0) {
    Print (L"[ERR] Cannot access /chosen in FDT\n");
    Status = EFI_LOAD_ERROR;
    goto Fail;
  }

  FdtSetProp ((VOID *)(UINTN)NewFdtBase, ChosenOff, "bootargs", CmdlineBuf, (UINT32)(AsciiStrLen (CmdlineBuf) + 1));
  if (InitrdBytes > 0) {
    BeStart = SwapBytes64 (O1_ABL_INITRD_BASE);
    BeEnd   = SwapBytes64 (O1_ABL_INITRD_BASE + InitrdBytes);
    FdtSetProp ((VOID *)(UINTN)NewFdtBase, ChosenOff, "linux,initrd-start", &BeStart, sizeof (BeStart));
    FdtSetProp ((VOID *)(UINTN)NewFdtBase, ChosenOff, "linux,initrd-end", &BeEnd, sizeof (BeEnd));
  } else {
    (VOID)FdtDelProp ((VOID *)(UINTN)NewFdtBase, ChosenOff, "linux,initrd-start");
    (VOID)FdtDelProp ((VOID *)(UINTN)NewFdtBase, ChosenOff, "linux,initrd-end");
  }

  /* Inject /chosen/framebuffer (simple-framebuffer) from UEFI GOP so 6.18 simpledrm + fbcon prints live on screen */
  {
    EFI_GRAPHICS_OUTPUT_PROTOCOL  *Gop = NULL;
    if (!EFI_ERROR (gBS->LocateProtocol (&gEfiGraphicsOutputProtocolGuid, NULL, (VOID **)&Gop)) &&
        (Gop != NULL) && (Gop->Mode != NULL) && (Gop->Mode->Info != NULL) &&
        (Gop->Mode->FrameBufferBase != 0))
    {
      UINT32       AddrCells = SwapBytes32 (2U);
      UINT32       SizeCells = SwapBytes32 (2U);
      UINT64       FbBase    = (UINT64)Gop->Mode->FrameBufferBase;
      UINT32       Width     = Gop->Mode->Info->HorizontalResolution;
      UINT32       Height    = Gop->Mode->Info->VerticalResolution;
      UINT32       Stride    = Gop->Mode->Info->PixelsPerScanLine * 4U;
      UINT64       FbSize    = (UINT64)Stride * (UINT64)Height;
      UINT64       FbReg[2];
      UINT32       BeW       = SwapBytes32 (Width);
      UINT32       BeH       = SwapBytes32 (Height);
      UINT32       BeS       = SwapBytes32 (Stride);
      CONST CHAR8  *Fmt      = (Gop->Mode->Info->PixelFormat == PixelRedGreenBlueReserved8BitPerColor)
                                 ? "x8b8g8r8"
                                 : "x8r8g8b8";
      INT32        FbOff;

      FdtSetProp ((VOID *)(UINTN)NewFdtBase, ChosenOff, "#address-cells", &AddrCells, sizeof (AddrCells));
      FdtSetProp ((VOID *)(UINTN)NewFdtBase, ChosenOff, "#size-cells", &SizeCells, sizeof (SizeCells));
      FdtSetProp ((VOID *)(UINTN)NewFdtBase, ChosenOff, "ranges", NULL, 0);

      FbOff = FdtSubnodeOffset ((VOID *)(UINTN)NewFdtBase, ChosenOff, "framebuffer");
      if (FbOff < 0) {
        FbOff = FdtAddSubnode ((VOID *)(UINTN)NewFdtBase, ChosenOff, "framebuffer");
      }
      if (FbOff >= 0) {
        FbReg[0] = SwapBytes64 (FbBase);
        FbReg[1] = SwapBytes64 (FbSize);
        FdtSetProp ((VOID *)(UINTN)NewFdtBase, FbOff, "compatible", "simple-framebuffer", sizeof ("simple-framebuffer"));
        FdtSetProp ((VOID *)(UINTN)NewFdtBase, FbOff, "reg", FbReg, sizeof (FbReg));
        FdtSetProp ((VOID *)(UINTN)NewFdtBase, FbOff, "width", &BeW, sizeof (BeW));
        FdtSetProp ((VOID *)(UINTN)NewFdtBase, FbOff, "height", &BeH, sizeof (BeH));
        FdtSetProp ((VOID *)(UINTN)NewFdtBase, FbOff, "stride", &BeS, sizeof (BeS));
        FdtSetProp ((VOID *)(UINTN)NewFdtBase, FbOff, "format", Fmt, (UINT32)(AsciiStrLen (Fmt) + 1));
        FdtSetProp ((VOID *)(UINTN)NewFdtBase, FbOff, "status", "okay", sizeof ("okay"));
        Print (L"      SimpleFB: 0x%lx (%ux%u, stride=%u, %a)\n", FbBase, Width, Height, Stride, Fmt);
      }
    }
  }
  FdtPack ((VOID *)(UINTN)NewFdtBase);

  /* Clear Linux ramoops region (0xA0000000..0xA00BFFFF) for fresh Linux pstore logs */
  ZeroMem ((VOID *)(UINTN)O1_PSTORE_BASE, O1_PSTORE_LINUX_SIZE);
  WriteBackDataCacheRange ((VOID *)(UINTN)O1_PSTORE_BASE, O1_PSTORE_LINUX_SIZE);

  Print (L"[5/5] Calling ExitBootServices & jumping to Linux kernel...\n");
  gBS->Stall (60000);
  FeedWatchdog ();

  Status = EFI_LOAD_ERROR;
  for (Retry = 0; Retry < 6; Retry++) {
    MemMapSize = 0;
    Status     = gBS->GetMemoryMap (&MemMapSize, NULL, &MapKey, &DescSize, &DescVer);
    if (Status != EFI_BUFFER_TOO_SMALL) {
      break;
    }
    MemMapSize += DescSize * 8;
    if (MemMap != NULL) {
      FreePool (MemMap);
    }
    MemMap = AllocatePool (MemMapSize);
    if (MemMap == NULL) {
      Status = EFI_OUT_OF_RESOURCES;
      break;
    }
    Status = gBS->GetMemoryMap (&MemMapSize, MemMap, &MapKey, &DescSize, &DescVer);
    if (EFI_ERROR (Status)) {
      continue;
    }
    *(volatile UINT64 *)(UINTN)O1_SKIP_WIN_EBS_ADDR = O1_SKIP_WIN_EBS_MAGIC;
    WriteBackDataCacheRange ((VOID *)(UINTN)O1_SKIP_WIN_EBS_ADDR, sizeof (UINT64));
    Status = gBS->ExitBootServices (ImageHandle, MapKey);
    if (!EFI_ERROR (Status)) {
      break;
    }
  }

  if (EFI_ERROR (Status)) {
    *(volatile UINT64 *)(UINTN)O1_SKIP_WIN_EBS_ADDR = 0ULL;
    Print (L"[ERR] ExitBootServices failed (%r)\n", Status);
    if (MemMap != NULL) {
      FreePool (MemMap);
    }
    goto Fail;
  }

  FeedWatchdog ();
  /* Arm DesignWare WDT (~28s, RMOD=0 direct warm reset, EN=1):
   * - If Linux boots, dw_wdt.ko takes over and feeds it continuously.
   * - If early boot hangs, HW WDT warm-reboots back to UEFI preserving 0xA0000000 pstore! */
  MmioWrite32 ((UINTN)O1_WDT_TORR_ADDR, 0xDDU);
  FeedWatchdog ();
  MmioWrite32 ((UINTN)O1_WDT_CR_ADDR, (MmioRead32 ((UINTN)O1_WDT_CR_ADDR) & ~2U) | 1U);
  FeedWatchdog ();
  ArmDisableInterrupts ();
  WriteBackInvalidateDataCacheRange ((VOID *)(UINTN)KernelEntry, (UINTN)ImageSize);
  WriteBackInvalidateDataCacheRange ((VOID *)(UINTN)NewFdtBase, NewFdtCap);
  if (InitrdBytes > 0) {
    WriteBackInvalidateDataCacheRange ((VOID *)(UINTN)O1_ABL_INITRD_BASE, (UINTN)InitrdBytes);
  }
  WriteBackInvalidateDataCacheRange ((VOID *)(UINTN)&O1JumpToLinux, 1024U);
  InvalidateInstructionCacheRange ((VOID *)(UINTN)KernelEntry, (UINTN)ImageSize);
  InvalidateInstructionCacheRange ((VOID *)(UINTN)&O1JumpToLinux, 1024U);

  O1JumpToLinux (NewFdtBase, KernelEntry);

Fail:
  *(volatile UINT64 *)(UINTN)O1_SKIP_WIN_EBS_ADDR = 0ULL;
  if (Root != NULL) {
    Root->Close (Root);
  }
  PauseBeforeReturn ();
  return Status;
}
