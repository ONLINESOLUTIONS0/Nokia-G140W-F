// g140wf-flash: Safe MTD slot composer, NAND block flasher, and tcboot flag
// manager for Nokia G-140W-F (EcoNet EN751221, Big-Endian MIPS32).
package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"hash/crc32"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"unsafe"
)

const (
	trxMagic        uint32 = 0x32524448 // "2RDH"
	trxHeaderSize          = 256
	trxLoadAddr     uint32 = 0x80002000
	bootramMaxSize         = 0x20000 // 128 KiB
	bootramMinSplit        = 0x300000
	slotMaxSize            = 0x2200000 // 34 MiB
	flagRecordBytes        = 24
	flagBlockSize          = 0x20000 // 128 KiB

	// Linux MIPS asm/ioctl.h MTD ioctl encodings (_IOC_READ=2, _IOC_WRITE=4)
	mtdMemGetInfo     uintptr = 0x40204d01
	mtdMemErase       uintptr = 0x80084d02
	mtdMemUnlock      uintptr = 0x80084d06
	mtdMemGetBadBlock uintptr = 0x80084d0b
	// Nokia/EcoNet stock kernel mtdchar flash-protection ioctls (from stock libupgradeimpl.so)
	mtdAluUnlock      uintptr = 0x80084d7e
	mtdAluRelock      uintptr = 0x80084d7d
	mtdTypeNand               = 4
	mtdWriteableFlag          = 0x400
	writeChunkBytes           = 16384 // match stock libupgradeimpl.so 16 KiB write buffer
)

type mtdInfoUser struct {
	Type      uint8
	Flags     uint32
	Size      uint32
	Erasesize uint32
	Writesize uint32
	Oobsize   uint32
	Padding   uint64
}

type eraseInfoUser struct {
	Start  uint32
	Length uint32
}

func die(format string, args ...any) {
	fmt.Fprintf(os.Stderr, "g140wf-flash: "+format+"\n", args...)
	os.Exit(1)
}

func jamCrc32(data []byte) uint32 {
	return crc32.ChecksumIEEE(data) ^ 0xffffffff
}

func readSysfsMtdName(devPath string) (string, error) {
	base := filepath.Base(devPath)
	b, err := os.ReadFile(filepath.Join("/sys/class/mtd", base, "name"))
	if err != nil {
		return "", err
	}
	return strings.TrimSpace(string(b)), nil
}

func openMtdChecked(devPath, expectedName string, rdwr bool) (*os.File, mtdInfoUser, error) {
	var info mtdInfoUser
	actualName, err := readSysfsMtdName(devPath)
	if err != nil {
		return nil, info, fmt.Errorf("cannot read sysfs name for %s: %w", devPath, err)
	}
	if actualName != expectedName {
		return nil, info, fmt.Errorf("%s partition name is %q, expected %q", devPath, actualName, expectedName)
	}
	mode := os.O_RDONLY
	if rdwr {
		mode = os.O_RDWR | os.O_SYNC
	}
	f, err := os.OpenFile(devPath, mode, 0)
	if err != nil {
		return nil, info, err
	}
	_, _, errno := syscall.Syscall(syscall.SYS_IOCTL, f.Fd(), mtdMemGetInfo, uintptr(unsafe.Pointer(&info)))
	if errno != 0 {
		f.Close()
		return nil, info, fmt.Errorf("MEMGETINFO %s: %v", devPath, errno)
	}
	if rdwr && (info.Flags&mtdWriteableFlag) == 0 {
		f.Close()
		return nil, info, fmt.Errorf("%s is read-only (flags=0x%x)", devPath, info.Flags)
	}
	return f, info, nil
}

func extractStockBootram(stockDev string) ([]byte, error) {
	f, _, err := openMtdChecked(stockDev, "linux", false)
	if err != nil {
		return nil, err
	}
	defer f.Close()

	hdr := make([]byte, trxHeaderSize)
	if _, err := io.ReadFull(f, hdr); err != nil {
		return nil, fmt.Errorf("read TRX header from %s: %w", stockDev, err)
	}
	if binary.BigEndian.Uint32(hdr[0:4]) != trxMagic {
		return nil, fmt.Errorf("%s does not start with 2RDH magic", stockDev)
	}
	klen := uint64(binary.BigEndian.Uint32(hdr[80:84]))
	rlen := uint64(binary.BigEndian.Uint32(hdr[84:88]))
	brlen := binary.BigEndian.Uint32(hdr[148:152])
	if brlen == 0 || brlen > bootramMaxSize {
		return nil, fmt.Errorf("unexpected stock bootram length %d in %s", brlen, stockDev)
	}
	ofs := uint64(trxHeaderSize) + klen + rlen
	if _, err := f.Seek(int64(ofs), io.SeekStart); err != nil {
		return nil, err
	}
	br := make([]byte, brlen)
	if _, err := io.ReadFull(f, br); err != nil {
		return nil, fmt.Errorf("read bootram at 0x%x from %s: %w", ofs, stockDev, err)
	}
	if br[0] != 0x5d {
		return nil, fmt.Errorf("stock bootram does not start with LZMA 0x5d byte (got 0x%02x)", br[0])
	}
	return br, nil
}

func validateSlotBImage(img []byte) error {
	if len(img) <= trxHeaderSize || len(img) > slotMaxSize {
		return fmt.Errorf("invalid image length %d", len(img))
	}
	if binary.BigEndian.Uint32(img[0:4]) != trxMagic {
		return errors.New("missing 2RDH magic")
	}
	hdrLen := binary.BigEndian.Uint32(img[4:8])
	totLen := binary.BigEndian.Uint32(img[8:12])
	hdrCrc := binary.BigEndian.Uint32(img[12:16])
	klen := binary.BigEndian.Uint32(img[80:84])
	rlen := binary.BigEndian.Uint32(img[84:88])
	loadAddr := binary.BigEndian.Uint32(img[124:128])
	brlen := binary.BigEndian.Uint32(img[148:152])

	if hdrLen != trxHeaderSize {
		return fmt.Errorf("unexpected header_len %d", hdrLen)
	}
	if uint64(totLen) != uint64(trxHeaderSize)+uint64(klen)+uint64(rlen)+uint64(brlen) {
		return fmt.Errorf("total_len mismatch: 0x%x != 0x100+0x%x+0x%x+0x%x", totLen, klen, rlen, brlen)
	}
	if int(totLen) > len(img) {
		return fmt.Errorf("truncated image: total_len=%d > file=%d", totLen, len(img))
	}
	if loadAddr != trxLoadAddr {
		return fmt.Errorf("unexpected load address 0x%08x (want 0x%08x)", loadAddr, trxLoadAddr)
	}
	if brlen == 0 || brlen > bootramMaxSize {
		return fmt.Errorf("invalid bootram length %d", brlen)
	}
	// OpenWrt nokia.sh expects bootram past the 3 MiB kernel_slave partition so it
	// cleanly reads bootram out of rootfs_slave during sysupgrade.
	brStart := uint64(trxHeaderSize) + uint64(klen) + uint64(rlen)
	if brStart < bootramMinSplit {
		return fmt.Errorf("bootram offset 0x%x is below kernel_slave boundary 0x%x", brStart, bootramMinSplit)
	}
	if img[brStart] != 0x5d {
		return fmt.Errorf("embedded bootram at 0x%x lacks LZMA header", brStart)
	}
	if got := jamCrc32(img[trxHeaderSize:totLen]); got != hdrCrc {
		return fmt.Errorf("JAMCRC mismatch: header=0x%08x computed=0x%08x", hdrCrc, got)
	}
	return nil
}

func cmdCompose(args []string) {
	var lzmaPath, stockDev, outPath string
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--lzma":
			i++
			lzmaPath = args[i]
		case "--stock-mtd":
			i++
			stockDev = args[i]
		case "--out":
			i++
			outPath = args[i]
		default:
			die("unknown compose arg %q", args[i])
		}
	}
	if lzmaPath == "" || stockDev == "" || outPath == "" {
		die("usage: compose --lzma FILE --stock-mtd /dev/mtd2 --out FILE")
	}

	lz, err := os.ReadFile(lzmaPath)
	if err != nil {
		die("read lzma payload: %v", err)
	}
	if len(lz) < 16 || len(lz)+trxHeaderSize+bootramMaxSize > slotMaxSize {
		die("lzma payload size out of bounds: %d", len(lz))
	}
	// Verify uncompressed size in LZMA header is concrete and fits below 0x80850000
	uncomp := binary.LittleEndian.Uint64(lz[5:13])
	if uncomp == 0xffffffffffffffff || uncomp == 0 || uncomp > 0x830000 {
		die("unsafe LZMA uncompressed size in header: 0x%x (limit 0x830000)", uncomp)
	}

	br, err := extractStockBootram(stockDev)
	if err != nil {
		die("extract bootram: %v", err)
	}

	totLen := trxHeaderSize + len(lz) + len(br)
	out := make([]byte, totLen)
	binary.BigEndian.PutUint32(out[0:4], trxMagic)
	binary.BigEndian.PutUint32(out[4:8], trxHeaderSize)
	binary.BigEndian.PutUint32(out[8:12], uint32(totLen))
	copy(out[16:48], "ABSNet-initramfs")
	binary.BigEndian.PutUint32(out[80:84], uint32(len(lz)))
	binary.BigEndian.PutUint32(out[84:88], 0)
	binary.BigEndian.PutUint32(out[124:128], trxLoadAddr)
	binary.BigEndian.PutUint32(out[148:152], uint32(len(br)))

	copy(out[trxHeaderSize:], lz)
	copy(out[trxHeaderSize+len(lz):], br)
	binary.BigEndian.PutUint32(out[12:16], jamCrc32(out[trxHeaderSize:totLen]))

	if err := validateSlotBImage(out); err != nil {
		die("self-check failed: %v", err)
	}
	if err := os.WriteFile(outPath, out, 0644); err != nil {
		die("write %s: %v", outPath, err)
	}
	sum := sha256.Sum256(out)
	fmt.Printf("Composed %s: %d bytes (kernel_lzma=%d bootram=%d sha256=%s)\n",
		outPath, len(out), len(lz), len(br), hex.EncodeToString(sum[:]))
}

func checkBadBlocks(f *os.File, size, eraseSize uint32) error {
	for off := uint64(0); off < uint64(size); off += uint64(eraseSize) {
		o := int64(off)
		r1, _, errno := syscall.Syscall(syscall.SYS_IOCTL, f.Fd(), mtdMemGetBadBlock, uintptr(unsafe.Pointer(&o)))
		if errno != 0 {
			return fmt.Errorf("MEMGETBADBLOCK at 0x%x: %v", off, errno)
		}
		if r1 != 0 {
			return fmt.Errorf("bad NAND block at offset 0x%x — refusing raw slot write", off)
		}
	}
	return nil
}

func eraseAndWriteMtd(f *os.File, info mtdInfoUser, payload []byte, label string) error {
	if uint64(len(payload)) > uint64(info.Size) {
		return fmt.Errorf("%s: payload %d exceeds mtd size %d", label, len(payload), info.Size)
	}
	padded := make([]byte, ((len(payload)+int(info.Erasesize)-1)/int(info.Erasesize))*int(info.Erasesize))
	for i := range padded {
		padded[i] = 0xff
	}
	copy(padded, payload)

	if err := checkBadBlocks(f, uint32(len(padded)), info.Erasesize); err != nil {
		return err
	}

	var aluUnlockBuf [32]byte // zeroed buffer as passed by stock libupgradeimpl.so mtd_write
	_, _, aluUnlockErr := syscall.Syscall(syscall.SYS_IOCTL, f.Fd(), mtdAluUnlock, uintptr(unsafe.Pointer(&aluUnlockBuf[0])))
	if aluUnlockErr == 0 {
		defer func() {
			relockBuf := info
			_, _, _ = syscall.Syscall(syscall.SYS_IOCTL, f.Fd(), mtdAluRelock, uintptr(unsafe.Pointer(&relockBuf)))
		}()
	}

	blocks := len(padded) / int(info.Erasesize)
	for b := 0; b < blocks; b++ {
		off := uint32(b) * info.Erasesize
		ei := eraseInfoUser{Start: off, Length: info.Erasesize}
		// Unlock best-effort (EcoNet NAND ignores or succeeds)
		_, _, _ = syscall.Syscall(syscall.SYS_IOCTL, f.Fd(), mtdMemUnlock, uintptr(unsafe.Pointer(&ei)))
		_, _, errno := syscall.Syscall(syscall.SYS_IOCTL, f.Fd(), mtdMemErase, uintptr(unsafe.Pointer(&ei)))
		if errno != 0 {
			return fmt.Errorf("%s MEMERASE at 0x%x: %v (aluUnlock=%v)", label, off, errno, aluUnlockErr)
		}
		if _, err := f.Seek(int64(off), io.SeekStart); err != nil {
			return err
		}
		chunk := padded[off : off+info.Erasesize]
		for cw := 0; cw < len(chunk); cw += writeChunkBytes {
			end := cw + writeChunkBytes
			if end > len(chunk) {
				end = len(chunk)
			}
			n, err := f.Write(chunk[cw:end])
			if err != nil {
				return fmt.Errorf("%s write at 0x%x: %w", label, off+uint32(cw), err)
			}
			if n != end-cw {
				return fmt.Errorf("%s short write at 0x%x: %d != %d", label, off+uint32(cw), n, end-cw)
			}
		}
		if b%8 == 0 || b == blocks-1 {
			fmt.Printf("  %s: %d/%d blocks written\n", label, b+1, blocks)
		}
	}
	_ = f.Sync()

	// Read-back verification across the exact payload bytes
	if _, err := f.Seek(0, io.SeekStart); err != nil {
		return err
	}
	got := make([]byte, len(payload))
	if _, err := io.ReadFull(f, got); err != nil {
		return fmt.Errorf("%s read-back failed: %w", label, err)
	}
	wantSum := sha256.Sum256(payload)
	gotSum := sha256.Sum256(got)
	if !bytes.Equal(wantSum[:], gotSum[:]) {
		return fmt.Errorf("%s READ-BACK VERIFY MISMATCH: want=%s got=%s",
			label, hex.EncodeToString(wantSum[:]), hex.EncodeToString(gotSum[:]))
	}
	fmt.Printf("  %s: read-back SHA-256 verified (%s)\n", label, hex.EncodeToString(gotSum[:12]))
	return nil
}

func cmdWriteSlot(args []string) {
	var mtdDev, partName, imgPath string
	var doWrite bool
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--mtd":
			i++
			mtdDev = args[i]
		case "--name":
			i++
			partName = args[i]
		case "--file":
			i++
			imgPath = args[i]
		case "--write":
			doWrite = true
		default:
			die("unknown write-slot arg %q", args[i])
		}
	}
	if mtdDev == "" || partName != "image1" || imgPath == "" {
		die("usage: write-slot --mtd /dev/mtd4 --name image1 --file FILE [--write]")
	}

	img, err := os.ReadFile(imgPath)
	if err != nil {
		die("read image: %v", err)
	}
	if err := validateSlotBImage(img); err != nil {
		die("invalid Slot B image: %v", err)
	}

	f, info, err := openMtdChecked(mtdDev, partName, doWrite)
	if err != nil {
		die("open target mtd: %v", err)
	}
	defer f.Close()

	if info.Type != mtdTypeNand || info.Erasesize != flagBlockSize || info.Writesize != 2048 || info.Size < uint32(len(img)) {
		die("unexpected MTD geometry on %s: type=%d erase=0x%x write=0x%x size=0x%x",
			mtdDev, info.Type, info.Erasesize, info.Writesize, info.Size)
	}

	blocksNeeded := ((uint32(len(img)) + info.Erasesize - 1) / info.Erasesize) * info.Erasesize
	if err := checkBadBlocks(f, blocksNeeded, info.Erasesize); err != nil {
		die("bad block check failed: %v", err)
	}

	if !doWrite {
		fmt.Printf("DRY-RUN OK: %s (%q) verified ready for %d bytes (%d eraseblocks, 0 bad blocks)\n",
			mtdDev, partName, len(img), blocksNeeded/info.Erasesize)
		return
	}
	if err := eraseAndWriteMtd(f, info, img, mtdDev); err != nil {
		die("write failed: %v", err)
	}
}

func readFlagBlk(devPath, name string) ([]byte, mtdInfoUser, error) {
	f, info, err := openMtdChecked(devPath, name, false)
	if err != nil {
		return nil, info, err
	}
	defer f.Close()
	if info.Erasesize != flagBlockSize {
		return nil, info, fmt.Errorf("%s erasesize=0x%x != 0x%x", devPath, info.Erasesize, flagBlockSize)
	}
	blk := make([]byte, info.Erasesize)
	if _, err := io.ReadFull(f, blk); err != nil {
		return nil, info, err
	}
	return blk, info, nil
}

func decodeWords(b []byte) [6]uint32 {
	var w [6]uint32
	for i := 0; i < 6; i++ {
		w[i] = binary.BigEndian.Uint32(b[i*4 : (i+1)*4])
	}
	return w
}

func encodeWords(dst []byte, w [6]uint32) {
	for i := 0; i < 6; i++ {
		binary.BigEndian.PutUint32(dst[i*4:(i+1)*4], w[i])
	}
}

func cmdBootflag(args []string) {
	if len(args) == 0 {
		die("usage: bootflag <show|oneshot-slot1|restore FILE> [--write] [--save-dir DIR] [--flag-dev /dev/mtd10] [--flagback-dev /dev/mtd11]")
	}
	action := args[0]
	flagDev := "/dev/mtd10"
	backDev := "/dev/mtd11"
	saveDir := ""
	restorePath := ""
	doWrite := false

	startIdx := 1
	if action == "restore" && len(args) > 1 {
		restorePath = args[1]
		startIdx = 2
	}
	for i := startIdx; i < len(args); i++ {
		switch args[i] {
		case "--write":
			doWrite = true
		case "--save-dir":
			i++
			saveDir = args[i]
		case "--flag-dev":
			i++
			flagDev = args[i]
		case "--flagback-dev":
			i++
			backDev = args[i]
		default:
			die("unknown bootflag arg %q", args[i])
		}
	}

	bFlag, _, err := readFlagBlk(flagDev, "flag")
	if err != nil {
		die("read flag: %v", err)
	}
	bBack, _, err := readFlagBlk(backDev, "flagback")
	if err != nil {
		die("read flagback: %v", err)
	}

	wf := decodeWords(bFlag)
	match := bytes.Equal(bFlag[:flagRecordBytes], bBack[:flagRecordBytes])
	names := [6]string{"commit", "next_active", "image0_is_valid", "image1_is_valid", "boot_fail_num", "active"}

	switch action {
	case "show":
		fmt.Println("Nokia G-140W-F boot flags:")
		for i := 0; i < 6; i++ {
			fmt.Printf("  w%d %-16s = %d (0x%08x)\n", i, names[i], wf[i], wf[i])
		}
		if match {
			fmt.Println("  records (0x00-0x17): MATCH")
		} else {
			fmt.Println("  records (0x00-0x17): MISMATCH")
		}
	case "oneshot-slot1":
		if !match {
			die("flag and flagback records differ — refusing to modify")
		}
		if wf[0] != 0 || wf[1] != 0 || wf[5] != 0 || wf[2] != 1 {
			die("unexpected pre-install boot flags (commit=%d next_active=%d img0=%d active=%d); expected clean Slot A stock",
				wf[0], wf[1], wf[2], wf[5])
		}
		newBlk := append([]byte(nil), bFlag...)
		// Trial-boot Slot B once: mtd0 bootloader sees next_active(1) != commit(0),
		// resets next_active=0 & commit=0 before jumping to image1 so any failed boot
		// returns cleanly to Slot A stock on the next power cycle.
		encodeWords(newBlk, [6]uint32{0, 1, 1, 1, 0, 1})
		if !doWrite {
			fmt.Println("DRY-RUN OK: oneshot-slot1 will set commit=0 next_active=1 image0_is_valid=1 image1_is_valid=1 boot_fail_num=0 active=1")
			return
		}
		if saveDir != "" {
			if err := os.MkdirAll(saveDir, 0755); err != nil {
				die("mkdir %s: %v", saveDir, err)
			}
			if err := os.WriteFile(filepath.Join(saveDir, "flag.blk0.bin"), bFlag, 0644); err != nil {
				die("save flag backup: %v", err)
			}
			if err := os.WriteFile(filepath.Join(saveDir, "flagback.blk0.bin"), bBack, 0644); err != nil {
				die("save flagback backup: %v", err)
			}
		}
		for _, pair := range [][2]string{{flagDev, "flag"}, {backDev, "flagback"}} {
			fw, info, err := openMtdChecked(pair[0], pair[1], true)
			if err != nil {
				die("open %s: %v", pair[0], err)
			}
			err = eraseAndWriteMtd(fw, info, newBlk, pair[0])
			fw.Close()
			if err != nil {
				die("update %s: %v", pair[0], err)
			}
		}
	case "restore":
		if restorePath == "" {
			die("restore requires a 128 KiB backup file path")
		}
		raw, err := os.ReadFile(restorePath)
		if err != nil || len(raw) != flagBlockSize {
			die("restore file must be %d bytes (%v)", flagBlockSize, err)
		}
		if !doWrite {
			rw := decodeWords(raw)
			fmt.Printf("DRY-RUN restore words: commit=%d next_active=%d img0=%d img1=%d fail=%d active=%d\n",
				rw[0], rw[1], rw[2], rw[3], rw[4], rw[5])
			return
		}
		for _, pair := range [][2]string{{flagDev, "flag"}, {backDev, "flagback"}} {
			fw, info, err := openMtdChecked(pair[0], pair[1], true)
			if err != nil {
				die("open %s: %v", pair[0], err)
			}
			err = eraseAndWriteMtd(fw, info, raw, pair[0])
			fw.Close()
			if err != nil {
				die("restore %s: %v", pair[0], err)
			}
		}
	default:
		die("unknown bootflag action %q (use show, oneshot-slot1, or restore)", action)
	}
}

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "Usage: g140wf-flash <compose|write-slot|bootflag|verify-image> [args]")
		os.Exit(2)
	}
	sub := os.Args[1]
	args := os.Args[2:]
	switch sub {
	case "compose":
		cmdCompose(args)
	case "write-slot":
		cmdWriteSlot(args)
	case "bootflag":
		cmdBootflag(args)
	case "verify-image":
		if len(args) != 1 {
			die("usage: verify-image FILE")
		}
		b, err := os.ReadFile(args[0])
		if err != nil {
			die("read: %v", err)
		}
		if err := validateSlotBImage(b); err != nil {
			die("invalid image: %v", err)
		}
		fmt.Printf("VALID Slot B image (%d bytes, mtdMax=%s)\n", len(b), strconv.FormatInt(slotMaxSize, 10))
	default:
		die("unknown command %q", sub)
	}
}
