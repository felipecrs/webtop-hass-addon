#!/usr/bin/env bash

set -ex

script_dir=$(dirname "$0")
readonly script_dir

cd "${script_dir}"

docker compose build

trap 'docker compose down' EXIT

if docker compose up --wait; then
    echo "Container started healthily" >&2
else
    docker compose logs --no-log-prefix
    echo "Container failed to start healthily, see logs above" >&2
    exit 1
fi

# Runs a command as the desktop user, on the desktop's display.
x() {
    docker compose exec -T -u abc -e HOME=/config -e DISPLAY=:1 -e XAUTHORITY=/config/.XDG/Xauthority webtop "$@"
}

gone() {
    ! "$@"
}

# The web UI is healthy before the desktop session has finished starting.
wait_for() {
    local description=$1
    shift
    for _ in $(seq 120); do
        if "$@" >/dev/null 2>&1; then
            return 0
        fi
        sleep 1
    done
    docker compose logs --no-log-prefix
    echo "Timed out waiting for ${description}, see logs above" >&2
    return 1
}

# Fails on any window other than the desktop itself, e.g. a Terminal nobody asked for.
check_only_desktop_windows() {
    local classes
    classes=$(x bash -c 'for w in $(xprop -root _NET_CLIENT_LIST | grep -o "0x[0-9a-f]*"); do xprop -id "${w}" WM_CLASS; done')
    if [[ -z "${classes}" ]] || grep -qv '"plasmashell"' <<<"${classes}"; then
        echo "The desktop shows unexpected windows (${1}):" >&2
        echo "${classes}" >&2
        exit 1
    fi
}

# Replaces the user's initialize.sh with one that records what started it and exits with the given code.
set_user_script() {
    docker compose exec -T -u abc webtop sh -c 'cat >/config/initialize.sh && chmod +x /config/initialize.sh && rm -f /tmp/initialize.parent' <<EOF
#!/bin/bash
ps -o args= -p \$(ps -o ppid= -p \$PPID) >/tmp/initialize.parent
exit ${1}
EOF
}

# Restarting the container logs in again, which runs the autostart entries again.
login_again() {
    docker compose restart
    docker compose up --wait
    wait_for "the KDE desktop" x xdotool search --onlyvisible --class plasmashell
}

# Records every start of Konsole, even one that closes before it can be seen.
docker compose exec -T webtop sh -c 'cat >/usr/local/bin/konsole && chmod +x /usr/local/bin/konsole' <<'EOF'
#!/bin/sh
touch /tmp/konsole-started
exec /usr/bin/konsole "$@"
EOF

# Without an initialize.sh there is nothing to show, not even a terminal that flashes by.
login_again
sleep 10
check_only_desktop_windows "no initialize.sh"
x test ! -e /tmp/konsole-started

# initialize.sh runs in Konsole at login, which closes once the script succeeds.
set_user_script 0
login_again
wait_for "initialize.sh to run in Konsole" x grep -q konsole /tmp/initialize.parent
x test -e /tmp/konsole-started
wait_for "Konsole to close" gone x xdotool search --onlyvisible --class konsole
check_only_desktop_windows "initialize.sh succeeded"

# When it fails, Konsole stays open with a shell.
set_user_script 1
login_again
wait_for "initialize.sh to run in Konsole" x grep -q konsole /tmp/initialize.parent
wait_for "Konsole to open" x xdotool search --onlyvisible --class konsole
sleep 3
x xdotool search --onlyvisible --class konsole
x pgrep -P "$(x pgrep -x konsole)" -x bash
