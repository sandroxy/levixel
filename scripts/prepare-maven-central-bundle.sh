#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
plugin_dir="$(cd "${script_dir}/.." && pwd)"
version="$(ruby -ryaml -e 'print YAML.load_file(ARGV.fetch(0)).fetch("version")' "${plugin_dir}/plugin.yaml")"
"${script_dir}/assert-release-version-available.sh" "${version}" --check-origin
repository_path="${plugin_dir}/dist/native-android/levixel-${version}-maven.zip"
artifact_dir="${plugin_dir}/dist/native-android"
bundle_name="levixel-${version}-maven-central.zip"
bundle_path="${artifact_dir}/${bundle_name}"

if [[ ! -f "${repository_path}" ]]; then
  echo "Build and verify the native release candidate before preparing Maven Central." >&2
  exit 1
fi

if ! command -v gpg >/dev/null 2>&1; then
  echo "GnuPG is required to verify the Maven Central signatures." >&2
  exit 1
fi

# A fixed-version repository is already the exact upload. Verify it before
# copying the same bytes. Never sign or package a second set of artifacts.
ruby -I "${script_dir}" -rverify-maven-reuse -e '
  repository, aar, version = ARGV
  MavenReuse.verify!(repository: repository, bundle: repository, aar: aar, version: version)
' "${repository_path}" "${artifact_dir}/levixel-${version}.aar" "${version}"

cp "${repository_path}" "${bundle_path}"
unzip -Z -t "${bundle_path}" >&2
bundle_bytes="$(wc -c < "${bundle_path}" | tr -d ' ')"
printf 'Central bundle %s bytes ZIP. Review organization usage before upload.\n' "${bundle_bytes}" >&2
checksum="$(shasum -a 256 "${bundle_path}" | awk '{print $1}')"
printf '%s  %s\n' "${checksum}" "${bundle_name}" > "${bundle_path}.sha256"
printf '%s\n' "${bundle_path}"
