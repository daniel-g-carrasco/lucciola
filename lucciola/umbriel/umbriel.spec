# Umbriel, packaged by Lucciola from a pinned upstream release tag.
#
# Lucciola's compositor: the Lucciola session runs Umbriel with the Noctalia
# shell on top (lucciola/build.sh, step 2). The version comes from the build
# (--define "umbriel_version X.Y.Z", UMBRIEL_VERSION in the Containerfile) and
# build-rpm.sh checks the tag's archive against its sha256 before rpmbuild
# runs. Built in the Containerfile's umbriel-rpm stage on the image's own
# base, so it links against the wlroots 0.20 the image ships (Umbriel needs
# >= 0.20.1 and < 0.21). Not in Fedora; Terra keeps only its newest build,
# which a pin cannot hold.
# Until 1.0.0 (2026-12) Umbriel had no releases and Lucciola pinned commits
# (0.1.0-0.1.git<commit>); 1.0.0 sorts above them.
#
# Lucciola's patches (each says why):
#   0001  untagged SDR decodes with sdr_transfer (gamma 2.2) while an SDR
#         gamut mapping is staged, as on HDR outputs: the panel's ICC
#         profile no longer lifts the shadows
#   0002  sRGB-tagged SDR (Chromium, Electron) decodes like untagged SDR
#         under that mapping, so one colour is shown as one value
#   0003  a profile's vcgt calibration is not staged with the mapping: the
#         curves are the screen's gamma ramp, which Lucciola's
#         color-calibration loads, so they are applied once
# 0001 and 0002 proposed upstream: noctalia-dev/umbriel#885.

Name:           umbriel
Version:        %{umbriel_version}
Release:        1%{?dist}
Summary:        Wayland compositor with scrolling, dwindle and master layouts
License:        MIT
URL:            https://github.com/noctalia-dev/umbriel
# Named after the package: the portal's tag archive is v<version>.tar.gz too.
Source0:        %{url}/archive/refs/tags/v%{version}.tar.gz#/%{name}-%{version}.tar.gz
Patch0:         0001-sdr-transfer-for-staged-sdr-mapping.patch
Patch1:         0002-srgb-tagged-like-untagged-under-sdr-mapping.patch
Patch2:         0003-vcgt-stays-with-the-gamma-ramp.patch

# The pkg-config names come from meson.build of the tag.
BuildRequires:  gcc-c++
BuildRequires:  meson
BuildRequires:  pkgconfig(wayland-server)
BuildRequires:  pkgconfig(wayland-client)
BuildRequires:  pkgconfig(wayland-protocols)
BuildRequires:  pkgconfig(wlroots-0.20)
BuildRequires:  pkgconfig(xkbcommon)
BuildRequires:  pkgconfig(libinput)
BuildRequires:  pkgconfig(libeis-1.0)
BuildRequires:  pkgconfig(pixman-1)
BuildRequires:  pkgconfig(tomlplusplus)
BuildRequires:  pkgconfig(nlohmann_json)
BuildRequires:  pkgconfig(cairo)
BuildRequires:  pkgconfig(pangocairo)
BuildRequires:  pkgconfig(libdrm)
BuildRequires:  pkgconfig(libdisplay-info)
BuildRequires:  pkgconfig(libudev)
BuildRequires:  pkgconfig(lcms2)
BuildRequires:  pkgconfig(libsystemd)
BuildRequires:  pkgconfig(xcb)
BuildRequires:  pkgconfig(xcb-icccm)
BuildRequires:  pkgconfig(xcb-ewmh)
BuildRequires:  pkgconfig(xcb-shape)
BuildRequires:  pkgconfig(xcb-randr)
BuildRequires:  pkgconfig(egl)
BuildRequires:  pkgconfig(glesv2)
BuildRequires:  pkgconfig(gbm)
BuildRequires:  pkgconfig(jemalloc)
BuildRequires:  systemd-rpm-macros
# Xwayland starts on demand for X11 applications.
Requires:       xorg-x11-server-Xwayland

%description
Umbriel is a Wayland compositor built on wlroots: scrolling, dwindle, master
and stacking layouts, per-output workspaces, window rules, colour management
with ICC profiles, and fluid animations. It pairs with the Noctalia shell.

%prep
%autosetup -n umbriel-%{version} -p1

%build
# lcms2 on: ICC characterization of the panel (color_profile); tests off: the
# harness needs a GPU and a session.
%meson -Dtests=disabled -Dlcms2=enabled -Djemalloc=enabled -Dlocaled=enabled
%meson_build

%install
%meson_install
# dinit user services (Umbriel ships them since 2026-11): Fedora starts the
# session with systemd (umbriel.service), so they are left out.
rm -rf %{buildroot}%{_prefix}/lib/dinit.d

%files
%license LICENSE
%doc README.md
%{_bindir}/umbriel
%{_bindir}/start-umbriel
%{_datadir}/umbriel/
%{_datadir}/wayland-sessions/umbriel.desktop
%{_userunitdir}/umbriel.service
%{_userunitdir}/umbriel-session.target
%{_userunitdir}/umbriel-shutdown.target

%changelog
* Sat Dec 12 2026 Daniel Grasso Carrasco <code@danielgrasso.com> - %{umbriel_version}-1
- Upstream release 1.0.0 (tag v1.0.0, commit 7bf60c5), built from the tag.
  0001 and 0002 rebased; 0003 leaves the vcgt calibration to the gamma
  ramp, as before 1.0.0.

* Sun Nov 22 2026 Daniel Grasso Carrasco <code@danielgrasso.com> - 0.1.0-0.1
- Built from a pinned upstream commit for the Lucciola image, with two
  colour patches (0001, 0002).
