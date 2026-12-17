#!/bin/bash
# EmuStation Builder
# Copyright (C) 2026  Marcel Joachim Kloubert
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU Affero General Public License for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <http://www.gnu.org/licenses/>.

# Package provisioning: security. SSH, firewall, fail2ban, sudo helper.
#  - sets owner and mode of the package files and checks the sudoers file with visudo,
#  - enables ssh, nftables and fail2ban (systemctl enable works offline in a chroot),
#  - makes sure sshd uses port 11911 (ssh.socket is disabled),
#  - masks services that listen on the network (avahi, cups, rpcbind, triggerhappy, exim4).
# The image build removes those packages and the SSH host keys (provision/common/app-10-security.sh);
# this script never removes a package and never touches host keys (device data).
# Only 11911 (SSH) and 11944 (web UI) may listen. Idempotent. When sourced, only the functions load.
set -euo pipefail

PV_NAME=10-security
# shellcheck source=package/usr/lib/emulationstation/provision/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# mask_listeners : masks the units of services that listen on the network, so nothing starts them
# again (for example after a later package install). Works offline.
mask_listeners() {
  systemctl mask avahi-daemon.service avahi-daemon.socket cups.service cups.socket cups.path \
    cups-browsed.service rpcbind.service rpcbind.socket triggerhappy.service triggerhappy.socket \
    exim4.service >/dev/null
  pv_log "Services masked: avahi, cups, rpcbind, triggerhappy, exim4"
}

security_main() {
  pv_set_file 0644 /etc/ssh/sshd_config.d/10-emulationstation.conf
  pv_set_file 0644 /etc/emulationstation-system/nftables.conf
  pv_set_file 0644 /etc/fail2ban/jail.d/emulationstation.conf
  pv_set_file 0644 /etc/fail2ban/filter.d/emulationstation-web.conf
  pv_set_file 0644 /etc/systemd/system/fail2ban.service.d/after-nftables.conf
  pv_set_file 0644 /etc/systemd/system/nftables.service.d/keep-f2b.conf
  pv_set_file 0644 /etc/systemd/system/nftables.service.d/emulationstation.conf
  pv_set_file 0644 /etc/systemd/system/ssh.socket.d/10-emulationstation.conf
  pv_set_file 0644 /etc/systemd/resolved.conf.d/10-emulationstation.conf
  pv_set_file 0755 /usr/lib/emulationstation/priv
  pv_set_file 0755 /usr/lib/emulationstation/wifi-apply
  pv_set_file 0440 /etc/sudoers.d/emulationstation
  # A broken sudoers file would lock out sudo completely, so stop here.
  visudo -cf "$R/etc/sudoers.d/emulationstation" >/dev/null || pv_die "sudoers file is invalid"
  pv_log "Package files: owner and mode set, sudoers file is valid"

  # Other NOPASSWD rules would weaken "sudo needs the password" (warning only)
  local other
  other=$(grep -rlE '^[^#]*NOPASSWD' "$R/etc/sudoers" "$R/etc/sudoers.d" 2>/dev/null |
    grep -v '/etc/sudoers.d/emulationstation$' || true)
  if [ -n "$other" ]; then
    pv_log "WARNING: other NOPASSWD rules found in: $(printf '%s' "$other" | tr '\n' ' ')"
  fi

  # Debian (bookworm and later) can run sshd with socket activation: ssh.socket (off by default)
  # listens on port 22 and ignores "Port" in sshd_config. We want ssh.service with our config
  # (port 11911), so the socket is disabled. The drop-in ssh.socket.d moves it to 11911 if it is
  # enabled by mistake.
  systemctl disable ssh.socket >/dev/null 2>&1 || true
  systemctl enable ssh.service
  pv_log "ssh.service enabled, ssh.socket disabled"

  systemctl enable nftables.service
  systemctl enable fail2ban.service
  pv_log "nftables and fail2ban enabled"

  mask_listeners
  # systemd-resolved: LLMNR/mDNS are switched off by resolved.conf.d/10-emulationstation.conf
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  security_main "$@"
fi
