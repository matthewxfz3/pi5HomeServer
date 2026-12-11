# shellcheck shell=bash
# Pi: setup step "docker": step_docker (apply) and the doctor checks that verify it.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

# Doctor checks that verify this step (run after the step by setup, and by doctor).
STEP_CHECKS_docker="docker_logs mem_limits"

step_docker() {
  if ! have docker || ! docker compose version >/dev/null 2>&1; then
    # shellcheck disable=SC1091
    . /etc/os-release
    local distro=$ID
    if [[ "$distro" == raspbian ]]; then distro=debian; fi
    apt_install ca-certificates curl
    install -m 0755 -d /etc/apt/keyrings
    http_get -m 60 "https://download.docker.com/linux/$distro/gpg" -o /etc/apt/keyrings/docker.asc
    chmod a+r /etc/apt/keyrings/docker.asc
    put_file /etc/apt/sources.list.d/docker.list 644 < <(printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/%s %s stable\n' \
      "$(dpkg --print-architecture)" "$distro" "$VERSION_CODENAME")
    APT_UPDATED=0
    apt_install docker-ce docker-ce-cli containerd.io docker-compose-plugin
  fi
  local cur new
  cur=$(cat /etc/docker/daemon.json 2>/dev/null || echo '{}')
  new=$(jq -S --arg s "$DOCKER_LOG_SIZE" --arg f "$DOCKER_LOG_FILES" \
    '. * {"log-driver":"json-file","log-opts":{"max-size":$s,"max-file":$f}}' <<<"$cur")
  put_file /etc/docker/daemon.json 644 < <(printf '%s\n' "$new")
  if [[ $LAST_CHANGED -eq 1 ]]; then systemctl restart docker; fi
  systemctl enable --quiet --now docker
  # Raspberry Pi OS boots with cgroup_disable=memory: Docker then silently ignores every
  # mem_limit in compose.yml. Re-enable the memory controller (applies after a reboot).
  boot_cmdline_add cgroup_enable=memory cgroup_memory=1
  ok "docker ready ($(docker --version | awk '{print $3}' | tr -d ,))"
}

# Outcome check: are container memory limits actually enforced by the kernel?
check_mem_limits() {
  if grep -qw memory "$(p /sys/fs/cgroup/cgroup.controllers)" 2>/dev/null; then
    report PASS mem-limits "memory cgroup on: container limits enforced"
  elif grep -qw cgroup_enable=memory "$(p /boot/firmware/cmdline.txt)" "$(p /boot/cmdline.txt)" 2>/dev/null; then
    report WARN mem-limits "container limits not enforced until reboot" "sudo reboot"
  else
    report FAIL mem-limits "memory cgroup off: container memory limits are ignored" "pi5 setup docker, then reboot"
  fi
}

check_docker_logs() {
  local d
  d=$(docker info --format '{{.LoggingDriver}}' 2>/dev/null || true)
  if [[ "$d" == json-file ]] && grep -q max-size /etc/docker/daemon.json 2>/dev/null; then
    report PASS docker-logs "json-file, $DOCKER_LOG_SIZE x $DOCKER_LOG_FILES"
  else
    report FAIL docker-logs "log limits not set (driver: ${d:-?})" "pi5 setup docker"
  fi
}
