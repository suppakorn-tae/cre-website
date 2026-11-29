#!/bin/sh
# Host log setup for production (ASVS V16.4.2, V16.4.3; ISO/IEC 27001 8.15, gap
# G2). Run as root on the app host. Production containers log to the host
# journal (compose.prod.yaml, driver journald, tag "cre.<container>"), so a
# log outlives the container that wrote it.
#
#   deploy/logs/setup.sh journald [--retention-days N] [--max-size SIZE] [--dry-run]
#       Keep the journal on disk for N days (default 90), at most SIZE
#       (default 2G). Needed once per host.
#
#   deploy/logs/setup.sh forward --host HOST [--port PORT] --ca FILE [--dry-run]
#       Also send every container log line to a separate log host over TLS
#       (syslog, RFC 5425), with a disk queue so nothing is lost while that host
#       is down. Off until you run this. Needs rsyslog and rsyslog-gnutls.
#       The receiving side is in deploy/logs/receiver.conf.example.
#
#   deploy/logs/setup.sh forward-off
#       Stop forwarding (removes the rsyslog file this script wrote).
#
# --dry-run prints the files instead of writing them and restarts nothing.
set -eu

journald_conf=${CRE_JOURNALD_CONF:-/etc/systemd/journald.conf.d/60-cre.conf}
rsyslog_conf=${CRE_RSYSLOG_CONF:-/etc/rsyslog.d/60-cre-forward.conf}
queue_dir=${CRE_RSYSLOG_QUEUE_DIR:-/var/spool/rsyslog}

die() {
  echo "logs/setup.sh: $*" >&2
  exit 2
}

cmd=${1:-}
[ $# -gt 0 ] && shift
days=90 size=2G host='' port=6514 ca='' dry=0
while [ $# -gt 0 ]; do
  case $1 in
    --retention-days) days=${2:?}; shift ;;
    --max-size) size=${2:?}; shift ;;
    --host) host=${2:?}; shift ;;
    --port) port=${2:?}; shift ;;
    --ca) ca=${2:?}; shift ;;
    --dry-run) dry=1 ;;
    *) die "unknown argument: $1" ;;
  esac
  shift
done

# out <path> <content>: writes the file (root only), or prints it on --dry-run.
out() {
  if [ "$dry" = 1 ]; then
    printf '# ---- %s\n%s\n' "$1" "$2"
    return
  fi
  mkdir -p "$(dirname "$1")"
  umask 022
  printf '%s\n' "$2" >"$1.tmp"
  mv "$1.tmp" "$1"
}
restart() { [ "$dry" = 1 ] || systemctl restart "$1"; }

case $cmd in
  journald)
    case $days in '' | *[!0-9]*) die "--retention-days must be a whole number" ;; esac
    # 0 would mean "no time limit" to journald.
    case $days in *[1-9]*) ;; *) die "--retention-days must be at least 1" ;; esac
    case $size in *[!0-9KMGT]* | '') die "--max-size must look like 2G or 500M" ;; esac
    out "$journald_conf" "# Written by deploy/logs/setup.sh. Container logs of the app (tag cre.*)
# stay on disk, readable by root and the groups journald gives access to
# (systemd-journal; also adm on Debian and Ubuntu, wheel on RHEL).
[Journal]
Storage=persistent
Compress=yes
SystemMaxUse=$size
MaxRetentionSec=${days}day"
    restart systemd-journald
    ;;

  forward)
    [ -n "$host" ] || die "forward needs --host"
    case $host in *[!A-Za-z0-9.-]*) die "--host must be a host name or IPv4 address" ;; esac
    case $port in '' | *[!0-9]*) die "--port must be a number" ;; esac
    [ -n "$ca" ] || die "forward needs --ca, the CA certificate of the log host"
    # The path goes into the rsyslog file inside quotes, and rsyslog reads a
    # relative path from its own working directory: absolute, plain characters.
    case $ca in /*) ;; *) die "--ca must be an absolute path" ;; esac
    case $ca in *[!A-Za-z0-9._/+@:-]*) die "--ca may only contain letters, digits and . _ / + @ : -" ;; esac
    [ "$dry" = 1 ] || [ -s "$ca" ] || die "--ca $ca is missing or empty"
    out "$rsyslog_conf" "# Written by deploy/logs/setup.sh. Sends the app's container logs (journald
# tag cre.*) to $host:$port over TLS, checking the log host's certificate and
# name. A disk-assisted queue keeps up to 1 GB while the log host is away.
module(load=\"imjournal\" StateFile=\"imjournal-cre.state\")
global(DefaultNetstreamDriver=\"gtls\" DefaultNetstreamDriverCAFile=\"$ca\")

if (\$!CONTAINER_TAG startswith \"cre.\") then {
  action(type=\"omfwd\" target=\"$host\" port=\"$port\" protocol=\"tcp\"
         StreamDriver=\"gtls\" StreamDriverMode=\"1\"
         StreamDriverAuthMode=\"x509/name\" StreamDriverPermittedPeers=\"$host\"
         template=\"RSYSLOG_SyslogProtocol23Format\"
         queue.type=\"LinkedList\" queue.filename=\"cre-forward\"
         queue.spoolDirectory=\"$queue_dir\" queue.maxDiskSpace=\"1g\"
         queue.saveOnShutdown=\"on\" action.resumeRetryCount=\"-1\")
}"
    if [ "$dry" = 0 ]; then
      # The disk queue lives here; rsyslog runs as syslog on Debian and Ubuntu
      # and as root elsewhere. 0755 on /var/spool/rsyslog is the Debian default.
      mkdir -p "$queue_dir"
      if id syslog >/dev/null 2>&1; then chown syslog:syslog "$queue_dir"; fi
      chmod 0750 "$queue_dir"
    fi
    restart rsyslog
    ;;

  forward-off)
    if [ "$dry" = 1 ]; then
      echo "would remove $rsyslog_conf"
    else
      rm -f "$rsyslog_conf"
      restart rsyslog
    fi
    ;;

  *)
    sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'
    [ -z "$cmd" ] || exit 2
    ;;
esac
