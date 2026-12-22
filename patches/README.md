# Changes to FFmpeg

`scripts/fetch-sources.sh` applies these, in order, to the unpacked release
tarball. A version bump that they no longer fit stops the build there.

They make encoders do less work per frame. **None changes a single output
byte** for samples within the format's bit depth, uses more threads or adds an
option. (10-bit input with values above 1023 is invalid; there the SSE2 DCT of
0001 rounds differently from the C one.)

| Patch | Encoders | CPU time per 1080p frame, one thread |
|---|---|---|
| 0001 10-bit forward DCT with SSE2 | prores_ks, prores_aw, 10-bit dnxhd | (part of the rows below) |
| 0002 ProRes quantising | prores_ks | 111 -> 21 ms (5.4x) |
| | prores_aw | 15.5 -> 7.8 ms (2.0x) |
| 0003 counting and writing Huffman codes | magicyuv | 6.3 -> 3.0 ms (2.1x) |
| | utvideo | 5.8 -> 3.0 ms (1.9x) |
| | ffvhuff | 1.9 -> 1.5 ms (1.2x) |
| 0004 DNxHR quantiser | dnxhd (`dnxhr_hqx`, `dnxhr_444`) | 17.0 -> 7.9 ms (2.1x) |

Measured on an i7-13700K. x86-64 uses SSE2 only, which every x86-64 CPU has,
so there is no runtime dispatch; other CPUs run C that skips the same work.

`estimate_dcs()` in the ProRes encoder counts the error of the second block
twice and that of the first not at all, as upstream does. It decides which
quantiser is picked, so correcting it would change the output.

To check a change: encode with an unpatched and a patched build and compare
`-f framemd5` output, over the pixel formats, predictors, profiles, odd sizes
(130x34, 722x406) and `-flags +ildct`, on film, noise and black.

# Changes to x264

`build_x264` in `scripts/build-deps.sh` applies `patches/x264/*.patch` to its
copy of the pinned x264 commit. A commit that they do not fit stops the build.

`x264/0001` makes the subpel motion search interpolate and compare in one
AVX2 kernel instead of through a temporary block. The bitstream is the same.
User cycles per frame, one thread, i7-13700K: 6-11% fewer at `medium`, 4-10%
fewer at the other presets from `veryfast` to `veryslow`, unchanged at
`ultrafast` and `superfast`, for 10-bit and on CPUs without AVX2. Efficiency
cores gain less (3% at `medium`).

To check a change: `make checkasm && ./checkasm8 && ./checkasm10`, and compare
the md5 of streams from a patched and an unpatched x264.

# Changes to x265

`build_x265` applies `patches/x265/*.patch` to its copy of the pinned 4.2, for
all three bit depths. The bitstream is the same.

- `x265/0001` is ours: AVX2 kernels (SAO statistics, 16x16 and 32x32 DCT and
  inverse DCT, psy-rd energy, sub-pel search in the lookahead), and C++ that no
  longer repeats a measurement or computes estimates that are never used.
- `x265/0002` is 23 commits from upstream (github.com/Multicorewareinc/x265,
  listed in the file) that came after 4.2. They speed up RDOQ and intra. Drop
  the file once `X265_TAG` contains them.

User cycles per frame, one thread, i7-13700K, both together with the two compiler
flags in `build_x265`: 19-22% fewer at 8-bit `medium` and `veryfast`, 14% at
`slow`, 12-14% for 10-bit. The new kernels need AVX2 (sign
bit hiding: SSE4.1); other CPUs gain less.

To check a change: compare the md5 of streams (`--no-info`) from a patched and
an unpatched x265. `-DENABLE_TESTS=ON` and `test/TestBench` help with the DCTs
and the older kernels, but TestBench does not know the new ones (`saoDiff8`,
`saoStatsEO`, `saoStatsBO`, `psyEnergy`, `satdAvg8x8x4`, `signHidePos`).

Include very low quality (`--crf 44` to `51`, `--bitrate 60`), `--nr-intra` and
random option mixes: two bugs in these patches showed up only there.

Repeat a mismatch with the unpatched encoder before believing it. These do not
reproduce their own output: x265 with threads and VBV or `--slices` (which can
also hang), `--ssim-rd` on tiny pictures, `--min-cu-size 32` on sizes that are
no multiple of 32, a reconfigure during the encode; x264 with threads and VBV,
or with `--sliced-threads`; ProRes `+ildct` where the height is no multiple of 32
(it reads outside the frame, and `prores_aw` can crash at 1280x720).
`dnxhr_444` crashes at 722x406, patched or not.
Pictures smaller than one CTU are refused by x265, with a varying exit code.
