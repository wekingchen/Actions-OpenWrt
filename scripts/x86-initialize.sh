#!/usr/bin/env bash
# Initialization on an ephemeral x86 GitHub runner. Benchmark-only APT snapshot
# prevents mirror/version drift; normal firmware builds keep rolling Ubuntu sources.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive LC_ALL=C
deps_url=${1:?dependency-list URL}
snapshot=${BENCH_APT_SNAPSHOT:-}
step() {
  local label=$1
  shift
  printf '\n[%s] %s\n' "$(date -u +%FT%TZ)" "$label"
  if "$@"; then
    printf '[%s] %s OK\n' "$(date -u +%FT%TZ)" "$label"
  else
    local status=$?
    echo "::error::$label failed (exit=$status); no build will start"
    return "$status"
  fi
}
# Bound even a silent filesystem cleanup. Preserve the existing cleanup scope.
step "Remove unused runner software" sudo timeout -k 30s 5m rm -rf \
  /etc/apt/sources.list.d* /usr/local/lib/android* /etc/docker* /etc/firefox* \
  /etc/mysql* /etc/php* /opt/google* /usr/share/dotnet* /usr/share/google* \
  /usr/share/moby* /usr/share/mysql* /usr/share/php* /opt/ghc

apt_opts=(-q -y -o Dpkg::Use-Pty=0 -o Acquire::Retries=2 \
  -o Acquire::http::Timeout=45 -o Acquire::https::Timeout=45 \
  -o DPkg::Lock::Timeout=60)
if [[ -n "$snapshot" ]]; then
  [[ "$snapshot" =~ ^[0-9]{8}T[0-9]{6}Z$ ]]
  . /etc/os-release
  [[ "$VERSION_CODENAME" == jammy ]]
  installed_apt=$(dpkg-query -W -f='${Version}' apt)
  dpkg --compare-versions "$installed_apt" ge 2.4.11
  echo "Benchmark uses Ubuntu's signed APT snapshot: $snapshot (APT $installed_apt)"
  # Canonical supports snapshots in current Jammy APT. Use official signed
  # sources, not floating mirrors or a permissive check-valid-until override.
  sudo tee /etc/apt/sources.list >/dev/null <<'APT'
deb [snapshot=yes signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] https://archive.ubuntu.com/ubuntu/ jammy main restricted universe multiverse
deb [snapshot=yes signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] https://archive.ubuntu.com/ubuntu/ jammy-updates main restricted universe multiverse
deb [snapshot=yes signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] https://archive.ubuntu.com/ubuntu/ jammy-backports main restricted universe multiverse
deb [snapshot=yes signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] https://security.ubuntu.com/ubuntu/ jammy-security main restricted universe multiverse
APT
  apt_opts+=(--snapshot "$snapshot")
fi
if [[ -n "$snapshot" ]]; then
  snapshot_log="$RUNNER_TEMP/x86-apt-snapshot.log"
  step "Refresh signed snapshot indexes" sudo -E timeout -k 30s 5m apt-get "${apt_opts[@]}" \
    -o APT::Update::Error-Mode=any update | tee "$snapshot_log"
  # Do not accept a silent fallback to current repositories even on an APT
  # version which claims to support the snapshot feature.
  for suite in jammy jammy-updates jammy-backports jammy-security; do
    grep -Eq "^(Get|Hit):[0-9]+ https://snapshot[.]ubuntu[.]com/ubuntu/$snapshot/? $suite (InRelease|Release)( |$)" "$snapshot_log" || {
      echo "::error::Cannot verify signed snapshot index for $suite at $snapshot"
      exit 1
    }
  done
else
  step "Refresh package indexes" sudo -E timeout -k 30s 5m apt-get "${apt_opts[@]}" \
    -o APT::Update::Error-Mode=any update
fi

echo "[$(date -u +%FT%TZ)] Fetch dependency list"
deps=$(timeout -k 10s 4m curl --fail --silent --show-error --location \
  --connect-timeout 20 --max-time 120 --retry 2 --retry-max-time 180 "$deps_url")
read -r -a packages <<< "$(printf '%s' "$deps" | tr '\n\r\t' '   ')"
((${#packages[@]} > 0))
for pkg in "${packages[@]}"; do
  [[ "$pkg" =~ ^[[:alnum:]][[:alnum:].+:-]*$ ]] || { echo "::error::Invalid dependency-list token"; exit 1; }
done
printf 'Installing %s dependency packages\n' "${#packages[@]}"
# Ordinary mirrors normally finish quickly. In the signed snapshot preflight,
# APT was still downloading package 356 of 406 at the old ten-minute cutoff.
install_budget=10m
if [[ -n "$snapshot" ]]; then install_budget=25m; fi
printf 'Dependency installation deadline: %s\n' "$install_budget"
step "Install build dependencies" sudo -E timeout -k 30s "$install_budget" apt-get "${apt_opts[@]}" \
  install "${packages[@]}"
step "Remove unused dependencies" sudo -E timeout -k 30s 5m apt-get "${apt_opts[@]}" autoremove --purge
step "Clean package archives" sudo -E timeout -k 30s 2m apt-get clean
step "Set timezone" sudo timeout -k 10s 1m timedatectl set-timezone "$TZ"
step "Set workspace owner" sudo timeout -k 10s 1m chown "$USER:$GROUPS" "$GITHUB_WORKSPACE"
echo "Installed host libc/compiler versions:"
dpkg-query -W -f='${binary:Package}=${Version}\n' 'libc6*' 'libc-dev-bin' 'gcc*' 'binutils*' | LC_ALL=C sort
