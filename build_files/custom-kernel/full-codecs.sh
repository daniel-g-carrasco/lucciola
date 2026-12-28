# shellcheck shell=bash
# The multimedia packages with every codec, sourced by custom-kernel/install.sh
# and tested by tests/full-codecs.test.sh with a fake dnf and rpm. Needs log,
# err, retry, retry_curl_strict, verify_key_fpr and trust_repo_file from
# 00-common.sh.
#
# Fedora ships its media libraries without the codecs it cannot distribute:
# ffmpeg-free, a Mesa and a libva that do not offer H.264 and HEVC to the GPU,
# a libheif that does not open iPhone photos. Universal Blue's images replace
# them with negativo17's builds; Fedora's own images do not. This does the same
# replacement on a base that still has Fedora's, and nothing on one where
# Universal Blue did it.

# negativo17 "fedora-multimedia". Verified 2026-08-25 against
# https://negativo17.org/repos/RPM-GPG-KEY-slaanesh (one primary key and its
# subkey; checked again 2026-10-20).
NEGATIVO17_FPR="0C5D0F470484AE2FC40A9B6597F3008993E8909B"
NEGATIVO17_REPO="${NEGATIVO17_REPO:-/etc/yum.repos.d/negativo17-fedora-multimedia.repo}"

# Taken from negativo17 whatever Fedora's version is: the list Universal Blue
# overrides (ublue-os/main, build_files/install.sh). Not all of them are
# installed; dnf skips those that are not.
CODEC_REPLACE=(
  intel-gmmlib intel-mediasdk intel-vpl-gpu-rt libva libva-intel-media-driver
  libheif mesa-dri-drivers mesa-filesystem mesa-libEGL mesa-libGL mesa-libgbm
  mesa-va-drivers mesa-vulkan-drivers
)
# Added, in place of Fedora's *-free builds.
CODEC_ADD=(
  ffmpeg ffmpeg-libs libavcodec libfdk-aac ffmpegthumbnailer
  intel-vaapi-driver libva-utils pipewire-libs-extra
)

# The repository file stays in the image for the gaming layer. Where this adds
# it the key stays too, as a local file: the published file names the key by
# URL, and dnf and rpm-ostree import whatever that URL serves without asking
# (review R2, 2026-10-20). The file says enabled=0, which is what rpm-ostree
# reads on an installed system: a third-party repository serves a layer only
# when a recipe asks for it.
negativo17_repo() {
  [[ ! -f "$NEGATIVO17_REPO" ]] || return 0
  local key=/etc/pki/rpm-gpg/RPM-GPG-KEY-negativo17-multimedia
  log "negativo17 fedora-multimedia repo absent from the base, adding it (key pinned)"
  retry_curl_strict https://negativo17.org/repos/RPM-GPG-KEY-slaanesh "$key" || return 1
  verify_key_fpr "$key" "$NEGATIVO17_FPR" "negativo17" || return 1
  rpm --import "$key" || return 1
  retry_curl_strict https://negativo17.org/repos/fedora-multimedia.repo /run/negativo17.repo || return 1
  trust_repo_file /run/negativo17.repo "$NEGATIVO17_REPO" "$key" || return 1
  sed -i 's/^enabled=1/enabled=0/' "$NEGATIVO17_REPO" || return 1
  rm -f /run/negativo17.repo
}

installed_names() { rpm -qa --qf '%{NAME}\n' | sort -u; }

# 0 with the full ffmpeg in the image, 1 otherwise. That Mesa and the others
# are still negativo17's at the end is validate-margine-system's to check.
full_codecs() {
  local before after gone
  if rpm -q ffmpeg >/dev/null 2>&1; then
    log "the base has the full codecs already"
    return 0
  fi
  log "the base has Fedora's own media libraries: replacing them with negativo17's"
  # For every dnf of this build, ahead of Fedora: without the priority a
  # newer Fedora build of Mesa (a security fix, 17-security-fixes) takes the
  # codecs away again. dnf's own override file, as Universal Blue does;
  # rpm-ostree does not read it.
  dnf -y config-manager setopt fedora-multimedia.enabled=1 fedora-multimedia.priority=90 || return 1
  before="$(installed_names)" || return 1
  retry 5 "${CODEC_RETRY_PAUSE:-30}" dnf -y distro-sync --refresh --skip-unavailable --repo=fedora-multimedia "${CODEC_REPLACE[@]}" || return 1
  retry 5 "${CODEC_RETRY_PAUSE:-30}" dnf -y install --refresh --allowerasing --setopt=install_weak_deps=False "${CODEC_ADD[@]}" || return 1
  after="$(installed_names)" || return 1
  # --allowerasing takes whatever stands in the way. Only Fedora's reduced
  # builds may: anything else leaving is a smaller system that still looks
  # consistent (THE CASCADE, 12-base-trim).
  gone="$(comm -23 <(printf '%s\n' "$before") <(printf '%s\n' "$after") | grep -vE -- '-free(-libs)?$|^libheif-ffmpeg$' || true)"
  if [[ -n "$gone" ]]; then
    err "replacing the media libraries removed more than Fedora's own builds: $(tr '\n' ' ' <<<"$gone")"
    return 1
  fi
  rpm -q ffmpeg >/dev/null 2>&1 || { err "ffmpeg is still not installed"; return 1; }
}
