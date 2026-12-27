#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# scripts/fetch-sources.sh
#
# Fetches and VERIFIES every pinned input into $SRC_DIR, then unpacks FFmpeg
# into $WORK_DIR. Every artefact is checked against versions.lock; a mismatch
# is a hard failure, never a warning.
#
# This script is also what makes the corresponding-source archive possible:
# after it runs, $SRC_DIR contains the complete, verified source of every GPL
# component we ship. scripts/corresponding-source.sh just packages it.
# ---------------------------------------------------------------------------
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
load_lock

require_lock FFMPEG_VERSION FFMPEG_URL FFMPEG_SHA256 FFMPEG_COMMIT \
             NVCODEC_TAG NVCODEC_COMMIT NVCODEC_REPO \
             X264_COMMIT X264_REPO X265_TAG X265_COMMIT X265_REPO \
             DAV1D_TAG DAV1D_COMMIT DAV1D_REPO \
             SVTAV1_TAG SVTAV1_COMMIT SVTAV1_REPO \
             AOM_TAG AOM_COMMIT AOM_REPO \
             VPX_TAG VPX_COMMIT VPX_REPO \
             OPUS_TAG OPUS_COMMIT OPUS_REPO \
             ZIMG_TAG ZIMG_COMMIT ZIMG_REPO \
             ZLIB_TAG ZLIB_COMMIT ZLIB_REPO \
             LIBVPL_TAG LIBVPL_COMMIT LIBVPL_REPO \
             AMF_TAG AMF_COMMIT AMF_REPO              VULKAN_HEADERS_TAG VULKAN_HEADERS_COMMIT VULKAN_HEADERS_REPO              SPIRV_HEADERS_TAG SPIRV_HEADERS_COMMIT SPIRV_HEADERS_REPO              GLSLANG_TAG GLSLANG_COMMIT GLSLANG_REPO \
             VMAF_TAG VMAF_COMMIT VMAF_REPO \
             OGG_TAG OGG_COMMIT OGG_REPO \
             VORBIS_TAG VORBIS_COMMIT VORBIS_REPO \
             WEBP_TAG WEBP_COMMIT WEBP_REPO \
             FREETYPE_TAG FREETYPE_COMMIT FREETYPE_REPO \
             HARFBUZZ_TAG HARFBUZZ_COMMIT HARFBUZZ_REPO \
             FRIBIDI_TAG FRIBIDI_COMMIT FRIBIDI_REPO \
             LIBASS_TAG LIBASS_COMMIT LIBASS_REPO \
             LIBVA_TAG LIBVA_COMMIT LIBVA_REPO \
             LIBDRM_TAG LIBDRM_COMMIT LIBDRM_REPO \
             IMPLIB_TAG IMPLIB_COMMIT IMPLIB_REPO \
             GMP_VERSION GMP_URL GMP_SHA256 \
             NETTLE_VERSION NETTLE_URL NETTLE_SHA256 \
             GNUTLS_VERSION GNUTLS_URL GNUTLS_SHA256 \
             BZIP2_VERSION BZIP2_URL BZIP2_SHA256 \
             XZ_VERSION XZ_URL XZ_SHA256 \
             LIBICONV_VERSION LIBICONV_URL LIBICONV_SHA256 \
             LAME_VERSION LAME_URL LAME_SHA256

mkdir -p "$SRC_DIR" "$WORK_DIR"

# --- FFmpeg ----------------------------------------------------------------
FF_TARBALL="$SRC_DIR/ffmpeg-$FFMPEG_VERSION.tar.xz"
fetch_tarball "$FFMPEG_URL" "$FF_TARBALL" "$FFMPEG_SHA256"

# Belt and braces: ffmpeg.org publishes no .sha256, only a PGP signature.
# The SHA256 in versions.lock is OURS; the signature is upstream's. Verify it
# when gpg is present so a compromised mirror cannot pass a hash we recorded
# from that same compromised mirror.
if command -v gpg >/dev/null 2>&1 && [ -n "${FFMPEG_SIG_URL:-}" ]; then
  curl -fsSL --retry 3 -o "$SRC_DIR/$(basename "$FFMPEG_SIG_URL")" "$FFMPEG_SIG_URL" || true
  if [ -f "$SRC_DIR/$(basename "$FFMPEG_SIG_URL")" ]; then
    if gpg --list-keys "$FFMPEG_GPG_FPR" >/dev/null 2>&1 \
       || gpg --keyserver keyserver.ubuntu.com --recv-keys "$FFMPEG_GPG_FPR" >/dev/null 2>&1; then
      if gpg --verify "$SRC_DIR/$(basename "$FFMPEG_SIG_URL")" "$FF_TARBALL" >/dev/null 2>&1; then
        log "PGP signature on the FFmpeg tarball verified against $FFMPEG_GPG_FPR"
      else
        die "FFmpeg tarball PGP signature verification FAILED"
      fi
    else
      warn "could not obtain FFmpeg release key $FFMPEG_GPG_FPR; skipping PGP check (SHA256 still enforced)"
    fi
  fi
else
  warn "gpg not available; relying on the SHA256 pin alone"
fi

# The release tarball plus our own changes to it, in patches/ (what and why:
# patches/README.md). The stamp holds their checksum: a tree unpacked with other
# patches, or before one was edited or removed, is unpacked again.
FF_TREE="$WORK_DIR/ffmpeg-$FFMPEG_VERSION"
FF_PATCHES="none"
for p in "$REPO_ROOT"/patches/*.patch; do
  [ -f "$p" ] && FF_PATCHES="$FF_PATCHES-$(cksum < "$p" | cut -d' ' -f1)"
done
if [ ! -f "$FF_TREE/configure" ] ||
   [ "$(cat "$FF_TREE/.tas-patches" 2>/dev/null)" != "$FF_PATCHES" ]; then
  log "unpacking FFmpeg $FFMPEG_VERSION"
  rm -rf "$FF_TREE"
  tar -C "$WORK_DIR" -xf "$FF_TARBALL"
  # GIT_CEILING_DIRECTORIES: the tree lies inside this repository, and there
  # `git apply` silently skips every path that is not below the current
  # directory of the repository it finds. Without one it applies them all.
  # Hence the two checks afterwards: skipped paths pass both, a patch that is
  # in passes only the reverse one.
  ff_apply() ( cd "$FF_TREE" &&
               GIT_CEILING_DIRECTORIES="$(cd "$WORK_DIR" && pwd -P)" git apply "$@" )
  for p in "$REPO_ROOT"/patches/*.patch; do
    [ -f "$p" ] || continue
    log "applying $(basename "$p")"
    ff_apply "$p" || die "$(basename "$p") does not apply to FFmpeg $FFMPEG_VERSION"
    if ! ff_apply -R --check "$p" || ff_apply --check "$p" 2>/dev/null; then
      die "$(basename "$p") was not applied"
    fi
  done
  echo "$FF_PATCHES" > "$FF_TREE/.tas-patches"
fi

# Assert the SONAME majors match versions.lock BEFORE building anything.
# If upstream ever changes one, every downstream consumer that hardcodes a
# DLL/so name breaks -- we want to know here, not after a 40-minute build.
# NOTE ON WHERE THE MAJOR ACTUALLY LIVES -- do not "simplify" this back to a
# single header.
#
# Six of the seven libraries declare LIB<X>_VERSION_MAJOR in
# lib<x>/version_major.h. libavutil does NOT: its version_major.h exists but
# is INTENTIONALLY EMPTY, and says so in its own comment --
#
#     /* This file is intentionally empty; it's only kept to fulfill make
#      * dependencies for ffbuild/libversion.sh. It is not installed. */
#
# -- while LIBAVUTIL_VERSION_MAJOR 61 lives in libavutil/version.h:81.
# (Verified against the unpacked 8.1.2 and 9.0.2 tarballs, not assumed.)
#
# So an `[ -f "$hdr" ] || hdr=...version.h` fallback can never fire for
# avutil: the file is present, merely empty. The old code then ran a grep
# pipeline that matched nothing, and because this script runs under
# `set -euo pipefail` the failing pipeline inside a command substitution
# aborted the shell BEFORE reaching `die` -- so the very first CI job exited
# non-zero with no diagnostic at all, and `needs: validate` silently skipped
# both the build and the source jobs.
#
# We therefore search BOTH headers for the value, in order, and fail loudly
# with the list of files searched if neither yields one.
check_soname() {
  local lib="$1" want="$2" upper base hdr got
  base="$WORK_DIR/ffmpeg-$FFMPEG_VERSION/lib$lib"
  upper="$(printf '%s' "$lib" | tr '[:lower:]' '[:upper:]')"
  got=""
  for hdr in "$base/version_major.h" "$base/version.h"; do
    [ -f "$hdr" ] || continue
    # `sed -n ...p` exits 0 whether or not it matched, so this cannot trip
    # `set -e`; and the `q` keeps it a single command (no pipe, hence no
    # SIGPIPE-under-pipefail hazard) so a miss is data, not a crash.
    got="$(sed -n "/^#define LIB${upper}_VERSION_MAJOR[[:space:]]/{s/.*[[:space:]]\\([0-9][0-9]*\\).*/\\1/p;q;}" "$hdr")"
    if [ -n "$got" ]; then break; fi
  done
  if [ -z "$got" ]; then
    die "cannot determine the SONAME major for lib$lib.
Searched for '#define LIB${upper}_VERSION_MAJOR <n>' in
    $base/version_major.h
    $base/version.h
Neither file defines it. Upstream moved the macro (again) -- fix
check_soname() in scripts/fetch-sources.sh. Refusing to build without
having verified the ABI majors that both consumers hardcode."
  fi
  [ "$got" = "$want" ] || die "SONAME DRIFT: lib$lib major is $got, versions.lock says $want.
Downstream consumers hardcode these. Update versions.lock AND tell both
consumers before proceeding."
}
check_soname avcodec    "$SONAME_AVCODEC"
check_soname avdevice   "$SONAME_AVDEVICE"
check_soname avfilter   "$SONAME_AVFILTER"
check_soname avformat   "$SONAME_AVFORMAT"
check_soname avutil     "$SONAME_AVUTIL"
check_soname swresample "$SONAME_SWRESAMPLE"
check_soname swscale    "$SONAME_SWSCALE"
log "SONAME majors match versions.lock"

# --- Dependencies ----------------------------------------------------------
# Fetched up to 8 at a time: nearly all of it is waiting for servers, and AMF
# alone (its repository carries sample binaries) takes as long as all the
# others together. Each fetch verifies its own hash or commit exactly as
# before. Each log is printed in one piece, in the order below, and the first
# fetch that failed stops the script. The ones still running then are left to
# finish, not killed: a checkout killed between its commit and its submodules
# would pass as complete in the next run.
FETCH_LOGS="$(mktemp -d)"
FETCH_PIDS=""
trap 'wait; rm -rf "$FETCH_LOGS"' EXIT
bg() {
  local n; n="$(echo $FETCH_PIDS | wc -w | tr -d ' ')"
  while [ "$(jobs -rp | wc -l)" -ge 8 ]; do sleep 0.2; done
  "$@" > "$FETCH_LOGS/$n" 2>&1 &
  FETCH_PIDS="$FETCH_PIDS $!"
}
bg fetch_git "$NVCODEC_REPO" "$NVCODEC_COMMIT" "$SRC_DIR/nv-codec-headers" "$NVCODEC_TAG"
bg fetch_git "$X264_REPO"    "$X264_COMMIT"    "$SRC_DIR/x264"             "$X264_TAG"
bg fetch_git "$X265_REPO"    "$X265_COMMIT"    "$SRC_DIR/x265"             "$X265_TAG"
bg fetch_git "$DAV1D_REPO"   "$DAV1D_COMMIT"   "$SRC_DIR/dav1d"            "$DAV1D_TAG"
bg fetch_git "$SVTAV1_REPO"  "$SVTAV1_COMMIT"  "$SRC_DIR/svt-av1"          "$SVTAV1_TAG"
bg fetch_git "$AOM_REPO"     "$AOM_COMMIT"     "$SRC_DIR/aom"              "$AOM_TAG"
bg fetch_git "$VPX_REPO"     "$VPX_COMMIT"     "$SRC_DIR/libvpx"           "$VPX_TAG"
bg fetch_git "$OPUS_REPO"    "$OPUS_COMMIT"    "$SRC_DIR/opus"             "$OPUS_TAG"
bg fetch_git "$ZLIB_REPO"    "$ZLIB_COMMIT"    "$SRC_DIR/zlib"             "$ZLIB_TAG"

# zimg backs the zscale filter, which TAS needs (ffmpegSettings.py:797).
bg fetch_git "$ZIMG_REPO"    "$ZIMG_COMMIT"    "$SRC_DIR/zimg"             "$ZIMG_TAG"

# libvmaf -- backs the `libvmaf` filter that Nelux/tests/test_software_encoders
# .py:181 hard-requires (it RAISES at :198, it does not skip).
bg fetch_git "$VMAF_REPO"    "$VMAF_COMMIT"    "$SRC_DIR/vmaf"             "$VMAF_TAG"

# --- safety-net codecs (see versions.lock; no consumer names these) --------
# libmp3lame is the only MP3 encoder on Linux and macOS; libvorbis replaces an
# experimental-gated native encoder; libwebp is the only WebP encoder at all.
bg fetch_git "$OGG_REPO"     "$OGG_COMMIT"     "$SRC_DIR/ogg"              "$OGG_TAG"
bg fetch_git "$VORBIS_REPO"  "$VORBIS_COMMIT"  "$SRC_DIR/vorbis"           "$VORBIS_TAG"
bg fetch_git "$WEBP_REPO"    "$WEBP_COMMIT"    "$SRC_DIR/libwebp"          "$WEBP_TAG"

# --- text rendering: subtitles=/ass burn-in and drawtext -------------------
# NOT needed for subtitle passthrough or transcode -- those codecs are native.
# Build order freetype -> harfbuzz -> fribidi -> libass is enforced in
# scripts/build-deps.sh; the fetch order here is irrelevant.
bg fetch_git "$FREETYPE_REPO" "$FREETYPE_COMMIT" "$SRC_DIR/freetype"       "$FREETYPE_TAG"
bg fetch_git "$HARFBUZZ_REPO" "$HARFBUZZ_COMMIT" "$SRC_DIR/harfbuzz"       "$HARFBUZZ_TAG"
bg fetch_git "$FRIBIDI_REPO"  "$FRIBIDI_COMMIT"  "$SRC_DIR/fribidi"        "$FRIBIDI_TAG"
bg fetch_git "$LIBASS_REPO"   "$LIBASS_COMMIT"   "$SRC_DIR/libass"         "$LIBASS_TAG"

# Windows + Linux only, but again: always fetched, for the source archive.
bg fetch_git "$LIBVPL_REPO"  "$LIBVPL_COMMIT"  "$SRC_DIR/libvpl"           "$LIBVPL_TAG"
bg fetch_git "$AMF_REPO"     "$AMF_COMMIT"     "$SRC_DIR/AMF"              "$AMF_TAG"

# Vulkan: Windows + Linux at build time, always fetched. The directory names
# must match dep_dir() in scripts/lib/common.sh.
bg fetch_git "$VULKAN_HEADERS_REPO" "$VULKAN_HEADERS_COMMIT" "$SRC_DIR/Vulkan-Headers" "$VULKAN_HEADERS_TAG"
bg fetch_git "$SPIRV_HEADERS_REPO"  "$SPIRV_HEADERS_COMMIT"  "$SRC_DIR/SPIRV-Headers"  "$SPIRV_HEADERS_TAG"
bg fetch_git "$GLSLANG_REPO"        "$GLSLANG_COMMIT"        "$SRC_DIR/glslang"        "$GLSLANG_TAG"

# --- VAAPI stack (linux/x86_64 only at build time, always fetched) ---------
# See versions.lock LIBVA_*/LIBDRM_*/IMPLIB_* for the whole argument. Short
# version: QSV on Linux needs VAAPI compiled in, VAAPI linked normally puts
# DT_NEEDED libva.so.2 into libavutil.so.60, that DT_NEEDED breaks nelux's
# manylinux_2_28 wheel, and Implib.so is what removes it.
#
# Fetched on EVERY platform even though only linux/x86_64 builds them, exactly
# like libvpl and AMF above: $SRC_DIR is what scripts/corresponding-source.sh
# packages, and Implib.so's emitted shim is compiled into a binary we ship, so
# all three have to be in the source archive and in licenses/.
bg fetch_git "$LIBDRM_REPO"  "$LIBDRM_COMMIT"  "$SRC_DIR/libdrm"           "$LIBDRM_TAG"
bg fetch_git "$LIBVA_REPO"   "$LIBVA_COMMIT"   "$SRC_DIR/libva"            "$LIBVA_TAG"
bg fetch_git "$IMPLIB_REPO"  "$IMPLIB_COMMIT"  "$SRC_DIR/Implib.so"        "$IMPLIB_TAG"

# --- TLS stack (Linux only at build time, always fetched for the archive) ---
# See versions.lock: GnuTLS is the ONLY GPL-compatible TLS backend FFmpeg
# 9.0.2 will accept (configure:7449-7450 rejects LibreSSL outright under
# --enable-gpl, :7552-7553 rejects OpenSSL in both directions).
# Tarballs, not git: gmp is Mercurial upstream, and GnuTLS/Nettle publish
# release tarballs as the canonical artefact.
bg fetch_tarball "$GMP_URL"    "$SRC_DIR/$(dep_tarball GMP)"    "$GMP_SHA256"
bg fetch_tarball "$NETTLE_URL" "$SRC_DIR/$(dep_tarball NETTLE)" "$NETTLE_SHA256"
bg fetch_tarball "$GNUTLS_URL" "$SRC_DIR/$(dep_tarball GNUTLS)" "$GNUTLS_SHA256"

# --- bzip2 / xz / libiconv (Windows + Linux at build time, always fetched) --
# See versions.lock BZIP2_*/XZ_*/LIBICONV_* for why these are built from
# source instead of taken from MSYS2 and from AlmaLinux's bzip2-devel /
# xz-devel: on Windows GNU ld prefers the .dll.a and the DLLs would import
# libbz2-1.dll / liblzma-5.dll / libiconv-2.dll; on Linux those packages ship
# only the shared library, so libavformat.so.62 grows a DT_NEEDED outside the
# manylinux_2_28 policy set. Both break the nelux wheel.
bg fetch_tarball "$BZIP2_URL"    "$SRC_DIR/$(dep_tarball BZIP2)"    "$BZIP2_SHA256"
bg fetch_tarball "$XZ_URL"       "$SRC_DIR/$(dep_tarball XZ)"       "$XZ_SHA256"
bg fetch_tarball "$LIBICONV_URL" "$SRC_DIR/$(dep_tarball LIBICONV)" "$LIBICONV_SHA256"

# --- LAME (all platforms) --------------------------------------------------
# Tarball rather than git because LAME has no git upstream: it is CVS on
# SourceForge. The SHA256 in versions.lock was verified against the
# downloaded archive.
bg fetch_tarball "$LAME_URL"     "$SRC_DIR/$(dep_tarball LAME)"     "$LAME_SHA256"

n=0
for pid in $FETCH_PIDS; do
  rc=0; wait "$pid" || rc=$?
  cat "$FETCH_LOGS/$n" >&2
  [ "$rc" = 0 ] || die "a fetch failed (exit status: $rc); its log is above"
  n=$((n + 1))
done
rm -rf "$FETCH_LOGS"
trap - EXIT

# --- completeness guard ----------------------------------------------------
# Everything above is written out by hand so each pin can carry its own
# reasoning. That readability is worth keeping, but it also means a pin added
# to versions.lock can be silently left unfetched -- and an unfetched
# dependency is a GPL corresponding-source hole, because
# scripts/corresponding-source.sh packages whatever is in $SRC_DIR.
#
# So: assert that EVERY component versions.lock pins is now present, using the
# same lock-derived inventory the packaging scripts use. Adding a pin without
# adding a fetch for it fails here, before any build time is spent.
missing=""
while IFS=' ' read -r prefix kind; do
  [ -n "$prefix" ] || continue
  case "$kind" in
    git)
      [ -d "$SRC_DIR/$(dep_dir "$prefix")/.git" ] \
        || missing="$missing
  $prefix -> $SRC_DIR/$(dep_dir "$prefix")  (git checkout)" ;;
    tarball)
      [ -f "$SRC_DIR/$(dep_tarball "$prefix")" ] \
        || missing="$missing
  $prefix -> $SRC_DIR/$(dep_tarball "$prefix")  (tarball)" ;;
  esac
done < <(lock_dep_keys)
[ -z "$missing" ] || die "versions.lock pins components that this script never fetched:$missing
Every pin must be fetched here, or the corresponding-source archive is
incomplete and the GPL source offer is a lie. Add the fetch above."

log "all sources fetched and verified into $SRC_DIR"
