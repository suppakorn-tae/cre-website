#!/bin/sh
# Sourced by the backup scripts (ASVS V13.3.1): for each secret NAME whose
# NAME_FILE is set (compose secrets and the keys volume, compose.backup.yaml),
# set NAME from that file in the calling script only. Nothing is exported, so
# the values stay out of the container's environment and out of `docker
# inspect`. Without NAME_FILE (a one-off `docker run --env-file`, as in the
# restore runbook) NAME is used as it is. Compose mounts no file for a secret
# whose variable is empty (the optional lock-bucket keys), so a missing or
# empty file leaves NAME unset.
for _name in BACKUP_S3_KEY BACKUP_S3_SECRET BACKUP_LOCK_S3_KEY BACKUP_LOCK_S3_SECRET \
  BACKUP_CIPHER_PASS S3_ACCESS_KEY S3_SECRET_KEY; do
  eval "_file=\${${_name}_FILE:-}"
  if [ -n "$_file" ] && [ -e "$_file" ]; then
    _value=$(cat "$_file") || exit 1
    if [ -n "$_value" ]; then eval "$_name=\$_value"; fi
  fi
done
unset _name _file _value
