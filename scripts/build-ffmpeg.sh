#!/bin/bash
# Rebuild the Apple silicon, self-contained Lumado helper using Xcode.
set -euo pipefail
[[ $(uname -m) == arm64 ]] || { echo "Build on Apple silicon in a native terminal." >&2; exit 1; }
export LC_ALL=C MACOSX_DEPLOYMENT_TARGET=15.0
cd "$(dirname "$0")/.."
work="$PWD/.build/record-tools"
mkdir -p "$work"
cd "$work"
jobs="${LUMADO_JOBS:-4}"
x264=b35605ace3ddf7c1a5d67a2eb553f034aef41d55
fetch() {
  if [[ ! -f "$1" ]]; then
    curl --fail --proto '=https' --location --retry 3 "$2" -o "$1.download"
    mv "$1.download" "$1"
  fi
  echo "$3  $1" | shasum -a 256 --check -
}
fetch ffmpeg-8.1.4.tar.xz https://ffmpeg.org/releases/ffmpeg-8.1.4.tar.xz 8155bdaf6640bfcec206d543a152832d1737a225eb64edf7d9e4f912f0f04bac
fetch x264.tar.gz "https://code.videolan.org/videolan/x264/-/archive/$x264/x264-$x264.tar.gz" cd71a7515b0e9a012e1ac9b1f8415bebcaf6fc97d4db32286642ac4c0fbe24f9
fetch pkgconf-2.4.3.tar.xz https://distfiles.ariadne.space/pkgconf/pkgconf-2.4.3.tar.xz 51203d99ed573fa7344bf07ca626f10c7cc094e0846ac4aa0023bd0c83c25a41

unpack() {
  mkdir -p "$1"
  tar -xf "$work/$2" -C "$1" --strip-components=1
}
build=$(mktemp -d "$work/build.XXXXXXXX")
cd "$build"
unpack pkg pkgconf-2.4.3.tar.xz
(
  cd pkg
  ./configure --prefix="$build/host" --disable-shared --enable-static
  make -j"$jobs"
  make install
)
(
  arch=arm64
  prefix="$build/$arch"
  mkdir -p "$prefix"
  cd "$prefix"
  unpack x264 x264.tar.gz
  unpack ff ffmpeg-8.1.4.tar.xz
  (
    cd x264
    CC="clang -arch $arch" ./configure --prefix="$prefix" --host="$arch-apple-darwin" \
      --disable-cli --enable-static --disable-opencl --disable-asm
    make -j"$jobs"
    make install
  )
  (
    cd ff
    # Avoid embedding the developer's local checkout name in -version.
    export PKG_CONFIG_PATH= PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig" PATH="$build/host/bin:$PATH"
    ./configure --prefix=/opt/lumado --enable-cross-compile --target-os=darwin --arch="$arch" \
      --cc="clang -arch $arch" --pkg-config=pkgconf --pkg-config-flags=--static \
      --enable-static --disable-shared --disable-autodetect --disable-x86asm --disable-debug \
      --disable-doc --disable-ffprobe --disable-ffplay --disable-network --disable-everything \
      --enable-gpl --enable-version3 --enable-libx264 --enable-zlib --enable-videotoolbox \
      --enable-protocol=file --enable-demuxer=mov,concat,image2,png_pipe,gif,srt \
      --enable-bsf=h264_mp4toannexb --enable-parser=h264,hevc,aac,png --enable-decoder=h264,hevc,aac,png,gif,alac,pcm_s16le,pcm_f32le,pcm_s16be,pcm_s24le,pcm_s32le,subrip \
      --enable-encoder=libx264,aac,png,gif,movtext --enable-muxer=mp4,gif,image2 \
      --enable-filter=scale,fps,palettegen,paletteuse,aresample,amix,format,aformat,setsar
    make -j"$jobs" ffmpeg
    cp ffmpeg "$prefix/ffmpeg"
  )
)
mv "$build/arm64/ffmpeg" "$build/ffmpeg"
[[ $(lipo "$build/ffmpeg" -archs) == arm64 ]]
codesign -s - --force "$build/ffmpeg"
"$build/ffmpeg" -version
mv "$build/ffmpeg" "$work/ffmpeg"
echo "Install $work/ffmpeg at Lumado.app/Contents/Helpers/ffmpeg"
