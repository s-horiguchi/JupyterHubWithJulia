#!/usr/bin/env bash
# Copy one file/directory to existing TLJH users and the new-user template.
# Usage: sudo bash copy_to_users.sh /path/to/demo.ipynb
# Existing items with the same name are skipped, including whole directories.
# Requires GNU cp with --update=none (Ubuntu 24.04/26.04).
set -euo pipefail
umask 022

if [[ $# -ne 1 ]]; then
    printf 'Usage: sudo bash %s FILE_OR_DIRECTORY\n' "$0" >&2
    exit 2
fi
if [[ ${EUID} -ne 0 ]]; then
    printf 'Run the whole script with sudo bash; /etc/skel requires root.\n' >&2
    exit 1
fi

for cmd_name in realpath basename getent mktemp cp chmod runuser rm; do
    command -v "$cmd_name" >/dev/null || {
        printf 'Required command not found: %s\n' "$cmd_name" >&2
        exit 1
    }
done

source_path="$(realpath -e -- "$1")"
[[ -f "$source_path" || -d "$source_path" ]] || {
    printf 'Not a regular file or directory: %s\n' "$source_path" >&2
    exit 1
}
[[ "$source_path" != / ]] || {
    printf 'Choose a teaching file or directory, not the filesystem root.\n' >&2
    exit 1
}
source_name="$(basename -- "$source_path")"
skel_dir='/etc/skel'
[[ -d "$skel_dir" ]] || {
    printf 'User template directory is missing: %s\n' "$skel_dir" >&2
    exit 1
}
passwd_records="$(getent passwd)"

# Stage a readable copy: a lecturer's private home may not be traversable by students.
# Only this temporary copy has its permissions changed.
staging_dir="$(mktemp -d /tmp/tljh-distribute.XXXXXXXX)"
trap 'rm -rf -- "$staging_dir"' EXIT
cp -R -- "$source_path" "$staging_dir/"
chmod -R u+rwX,go+rX,go-w -- "$staging_dir"
staged_source="${staging_dir}/${source_name}"

copy_item() {
    local target_user="$1" target_home="$2"
    local destination="${target_home}/${source_name}"

    if [[ -e "$destination" || -L "$destination" ]]; then
        printf 'SKIP %s (already exists)\n' "$destination"
        return 0
    fi

    if [[ "$target_user" == root ]]; then
        cp -R --update=none -T -- "$staged_source" "$destination"
    else
        # Copy as the student so their new copy is owned by them and is editable.
        runuser -u "$target_user" -- \
            cp -R --update=none -T -- "$staged_source" "$destination"
    fi
    printf 'COPY %s\n' "$destination"
}

copy_item root "$skel_dir"
student_count=0
while IFS=: read -r account account_password account_uid account_gid account_gecos account_home account_shell; do
    [[ "$account" == jupyter-* ]] || continue
    if [[ ! -d "$account_home" ]]; then
        printf 'SKIP %s (home directory does not exist: %s)\n' "$account" "$account_home"
        continue
    fi
    copy_item "$account" "$account_home"
    student_count=$((student_count + 1))
done <<< "$passwd_records"

printf 'Done. Checked %s existing TLJH accounts and the new-user template.\n' "$student_count"
