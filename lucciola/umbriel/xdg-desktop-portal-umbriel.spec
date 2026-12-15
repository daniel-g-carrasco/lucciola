# xdg-desktop-portal-umbriel, packaged by Lucciola from a pinned upstream
# release tag: Umbriel's portal backend (ScreenCast, Screenshot,
# GlobalShortcuts, InputCapture), its share picker and, since 1.0.0, the
# global shortcuts editor (umbriel global-shortcuts-configure). Built next to
# Umbriel in the Containerfile's umbriel-rpm stage; the version comes from the
# build (--define "portal_version X.Y.Z", UMBRIEL_PORTAL_VERSION in the
# Containerfile), the tag's archive checked against its sha256 by
# build-rpm.sh. Lucciola's umbriel-portals.conf sends those interfaces to it,
# and the rest to the GNOME and GTK backends.

Name:           xdg-desktop-portal-umbriel
Version:        %{portal_version}
Release:        1%{?dist}
Summary:        xdg-desktop-portal backend for the Umbriel compositor
License:        MIT
URL:            https://github.com/noctalia-dev/xdg-desktop-portal-umbriel
# Named after the package: Umbriel's tag archive is v<version>.tar.gz too.
Source0:        %{url}/archive/refs/tags/v%{version}.tar.gz#/%{name}-%{version}.tar.gz

BuildRequires:  gcc-c++
BuildRequires:  meson
BuildRequires:  pkgconfig(sdbus-c++)
BuildRequires:  pkgconfig(libpipewire-0.3)
BuildRequires:  pkgconfig(wayland-client)
BuildRequires:  pkgconfig(wayland-server)
BuildRequires:  pkgconfig(wayland-protocols)
BuildRequires:  pkgconfig(wayland-egl)
BuildRequires:  pkgconfig(libdrm)
BuildRequires:  pkgconfig(gbm)
BuildRequires:  pkgconfig(cairo)
BuildRequires:  pkgconfig(cairo-ft)
BuildRequires:  pkgconfig(tomlplusplus)
BuildRequires:  pkgconfig(nlohmann_json)
BuildRequires:  pkgconfig(egl)
BuildRequires:  pkgconfig(glesv2)
BuildRequires:  pkgconfig(freetype2)
BuildRequires:  pkgconfig(fontconfig)
BuildRequires:  pkgconfig(pango)
BuildRequires:  pkgconfig(harfbuzz)
BuildRequires:  pkgconfig(xkbcommon)
BuildRequires:  pkgconfig(glib-2.0)
BuildRequires:  stb_image_resize2-devel
BuildRequires:  systemd-rpm-macros
Requires:       xdg-desktop-portal
Requires:       umbriel

%description
The xdg-desktop-portal backend for Umbriel: screen sharing and screenshots
through PipeWire, global shortcuts and input capture, with a share picker
and a global shortcuts editor.

%prep
%autosetup -n xdg-desktop-portal-umbriel-%{version} -p1

%build
%meson -Dtests=false
%meson_build

%install
%meson_install

%files
%license LICENSE
%{_libexecdir}/xdg-desktop-portal-umbriel
%{_libexecdir}/umbriel-share-picker
%{_bindir}/umbriel-global-shortcuts-editor
%{_datadir}/xdg-desktop-portal/portals/umbriel.portal
%{_datadir}/xdg-desktop-portal/umbriel-portals.conf
%{_datadir}/xdg-desktop-portal-umbriel/
%{_datadir}/dbus-1/services/org.freedesktop.impl.portal.desktop.umbriel.service
%{_userunitdir}/xdg-desktop-portal-umbriel.service

%changelog
* Tue Dec 15 2026 Daniel Grasso Carrasco <code@danielgrasso.com> - %{portal_version}-1
- Upstream release 1.1.0 (tag v1.1.0, commit dc36ea1), built from the tag;
  it shares a region of an output in a screencast.

* Sat Dec 12 2026 Daniel Grasso Carrasco <code@danielgrasso.com> - %{portal_version}-1
- Upstream release 1.0.0 (tag v1.0.0, commit 605ae52), built from the tag;
  it adds the global shortcuts editor.

* Sun Nov 22 2026 Daniel Grasso Carrasco <code@danielgrasso.com> - 0.1.0-0.1
- Built from a pinned upstream commit for the Lucciola image.
