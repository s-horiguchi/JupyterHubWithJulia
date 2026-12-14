#!/usr/bin/env bash
# Snapshot the existing Julia 1.13.5 environment and register a shared lecture kernel.
# Run on the lecture VM: sudo bash configure_julia_lecture_2026.sh
# Restore from an exported environment: sudo bash configure_julia_lecture_2026.sh /path/to/extracted/environment
set -euo pipefail
umask 022
trap 'printf "ERROR: setup stopped at line %s. The source environment was not replaced.\n" "$LINENO" >&2' ERR

if [[ "${EUID}" -ne 0 ]]; then
    printf 'Run this script with sudo bash.\n' >&2
    exit 1
fi

julia_version='1.13.5'
julia_bin="/opt/julia/${julia_version}/bin/julia"
shared_depot="/opt/julia/${julia_version}/local/share/julia"
system_depot="/opt/julia/${julia_version}/share/julia"
source_env="${1:-${shared_depot}/environments/v1.13}"
course_env='/opt/julia/environments/lecture-2026'
jupyter_data='/opt/tljh/user/share/jupyter'
kernel_spec='julia-lecture-2026'
kernel_dir="${jupyter_data}/kernels/${kernel_spec}"
export_dir="$(pwd -P)"
# Do not put an archive inside the directory being archived.
case "${export_dir}" in
    "${course_env}"|"${course_env}"/*) export_dir='/var/tmp' ;;
esac

[[ -x "${julia_bin}" ]] || { printf 'Julia executable missing: %s\n' "${julia_bin}" >&2; exit 1; }
[[ -x /opt/tljh/user/bin/jupyter ]] || { printf 'The TLJH user environment is missing.\n' >&2; exit 1; }
[[ -d "${export_dir}" && -w "${export_dir}" ]] || { printf 'Run from a writable directory.\n' >&2; exit 1; }

has_manifest() {
    [[ -f "$1/Manifest-v1.13.toml" || -f "$1/Manifest.toml" ]]
}

# An existing lecture environment is reused, never refreshed from a newer source.
if [[ -e "${course_env}" ]]; then
    [[ -f "${course_env}/Project.toml" ]] && has_manifest "${course_env}" || {
        printf 'The existing lecture directory is incomplete: %s\n' "${course_env}" >&2
        printf 'Inspect that directory before retrying; it has not been overwritten.\n' >&2
        exit 1
    }
    printf 'Reusing the saved lecture environment: %s\n' "${course_env}"
else
    [[ -f "${source_env}/Project.toml" ]] && has_manifest "${source_env}" || {
        printf 'Project.toml and a Manifest are required in: %s\n' "${source_env}" >&2
        printf 'Stopping rather than resolving a new set of package versions.\n' >&2
        exit 1
    }
    install -d -m 0755 /opt/julia/environments
    staging_dir="$(mktemp -d /opt/julia/environments/.lecture-2026.XXXXXXXX)"
    chmod 0755 "${staging_dir}"
    for name in Project.toml Manifest.toml Manifest-v1.13.toml LocalPreferences.toml; do
        if [[ -f "${source_env}/${name}" ]]; then
            install -m 0644 -- "${source_env}/${name}" "${staging_dir}/${name}"
        fi
    done
    mv -T -- "${staging_dir}" "${course_env}"
    printf 'Copied the current environment to: %s\n' "${course_env}"
fi

install -d -m 0755 "${jupyter_data}/kernels"
printf 'Preparing the saved environment and its shared compilation cache...\n'

env \
    JULIA_DEPOT_PATH="${shared_depot}:${system_depot}" \
    JULIA_LOAD_PATH='@:@stdlib' \
    JULIA_PKG_PRECOMPILE_AUTO=0 \
    JULIA_NUM_PRECOMPILE_TASKS=4 \
    JUPYTER_DATA_DIR="${jupyter_data}" \
    LECTURE_ENV="${course_env}" \
    LECTURE_JULIA_BIN="${julia_bin}" \
    LECTURE_KERNEL_SPEC="${kernel_spec}" \
    "${julia_bin}" --startup-file=no --project="${course_env}" - <<'JULIA'
using Pkg, TOML

VERSION == v"1.13.5" || error("This snapshot script requires Julia 1.13.5.")
course_env = ENV["LECTURE_ENV"]
project = TOML.parsefile(joinpath(course_env, "Project.toml"))
required = ["IJulia", "Catalyst", "OrdinaryDiffEqDefault", "JumpProcesses", "Plots"]
missing = setdiff(required, collect(keys(get(project, "deps", Dict()))))
isempty(missing) || error("Missing direct lecture dependencies: $(join(missing, ", ")).")

manifest_path = joinpath(course_env, "Manifest-v1.13.toml")
isfile(manifest_path) || (manifest_path = joinpath(course_env, "Manifest.toml"))
manifest = TOML.parsefile(manifest_path)
manifest_format = get(manifest, "manifest_format", "unknown")
println("Manifest: ", manifest_path, " (format ", manifest_format, ")")
manifest_format in ("2.0", "2.1") || error("Unsupported manifest format: $(manifest_format)")
for (name, entries) in get(manifest, "deps", Dict())
    for entry in entries
        haskey(entry, "path") && error("$(name) uses a local development path. Its source must be archived separately.")
    end
end

# A Manifest is already present; instantiate restores its versions without Pkg.update/add/resolve.
Pkg.instantiate(; julia_version_strict=true)
Pkg.precompile(; strict=true)

open(joinpath(course_env, "PackageStatus.txt"), "w") do io
    Pkg.status(; mode=Pkg.PKGMODE_MANIFEST, io=io)
end
write(joinpath(course_env, "JuliaVersion.txt"), string(VERSION, '\n'))

using IJulia
kernel_path = IJulia.installkernel(
    "Julia lecture 2026",
    "--startup-file=no",
    "--project=" * course_env;
    julia=Cmd([ENV["LECTURE_JULIA_BIN"]]),
    specname=ENV["LECTURE_KERNEL_SPEC"],
    displayname="Julia 1.13.5 (Lecture 2026)",
    env=Dict(
        "JULIA_LOAD_PATH" => "@:@stdlib",
        # ':' expands to each student's own default depot list, including ~/.julia.
        "JULIA_DEPOT_PATH" => ":",
    ),
)
println("Registered lecture kernel: ", kernel_path)
JULIA

# Only the administrator can change the course project and common package store.
chown -R root:root "${course_env}"
chmod -R a+rX,go-w "${course_env}" "${shared_depot}" "${kernel_dir}"
install -m 0644 -- "${kernel_dir}/kernel.json" "${course_env}/kernel.json"
script_destination="${course_env}/configure_julia_lecture_2026.sh"
if [[ "$(readlink -f -- "${BASH_SOURCE[0]}")" != "${script_destination}" ]]; then
    install -m 0644 -- "${BASH_SOURCE[0]}" "${script_destination}"
fi

cat > "${course_env}/REBUILD.txt" <<'TEXT'
Lecture environment snapshot: Julia 1.13.5, Linux x86_64.

This directory stores the Julia project, exact resolved dependency versions,
optional LocalPreferences, package status, kernel settings and setup script.
It does not contain notebooks, student files, Julia binaries or package sources.

Rebuild on another compatible TLJH VM with Julia 1.13.5 already installed at
/opt/julia/1.13.5/bin/julia:
1. Extract this archive to a directory owned by the administrator.
2. Run the included configure_julia_lecture_2026.sh with sudo and pass the
   extracted directory as its first argument.
3. Pkg.instantiate downloads the versions recorded in the saved Manifest.
4. Select 'Julia 1.13.5 (Lecture 2026)' in JupyterLab.

Keep this archive outside the VM, together with the lecture notebooks and the
base TLJH installation configuration. Package downloads require their upstream
sources to remain available. A VM/disk snapshot provides a stronger offline backup.

The lecture project is read-only to students. To add experimental dependencies,
use a separate writable copy of the project, rather than changing the course copy.
TEXT

stamp="$(date -u +%Y%m%dT%H%M%SZ)"
bundle="${export_dir}/lecture_2026_environment-${stamp}.tar.gz"
tar -czf "${bundle}" -C "${course_env}" .
chmod 0644 "${bundle}"
if [[ -n "${SUDO_UID:-}" && -n "${SUDO_GID:-}" ]]; then
    chown "${SUDO_UID}:${SUDO_GID}" "${bundle}"
fi

/opt/tljh/user/bin/jupyter kernelspec list
printf '\nSelect this kernel in JupyterLab: Julia 1.13.5 (Lecture 2026)\n'
printf 'Active project should be: %s/Project.toml\n' "${course_env}"
printf 'Download and retain this environment archive: %s\n' "${bundle}"
printf 'No JupyterHub restart is required; change/restart the notebook kernel.\n'
