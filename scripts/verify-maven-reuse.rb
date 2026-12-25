require "digest"
require "open3"
require "tmpdir"

# Verify existing signatures; this never imports or exports private keys.
module MavenReuse
  class Error < StandardError; end
  SIGNER = "76C15313941EDE0281DB835E36B1957F0CEFA6B3".freeze
  HASHES = {"md5" => Digest::MD5, "sha1" => Digest::SHA1, "sha256" => Digest::SHA256}.freeze
  ARCHIVED_HASHES = HASHES.merge("sha512" => Digest::SHA512).freeze

  module_function

  def command(*arguments)
    output, error, status = Open3.capture3(*arguments)
    raise Error, "Maven reuse verification failed: #{error.strip}" unless status.success?
    output
  end

  def payloads(version)
    raise Error, "Invalid Maven version" unless version.match?(/\A\d+\.\d+\.\d+\z/)
    [".aar", ".pom", ".module", "-sources.jar", "-javadoc.jar"].map do |suffix|
      "levixel-#{version}#{suffix}"
    end
  end

  def inventory(version, signed:, archived: false)
    hashes = archived ? ARCHIVED_HASHES : HASHES
    payloads(version).flat_map do |file|
      entries = [file] + hashes.keys.map { |hash| "#{file}.#{hash}" }
      entries << "#{file}.asc" if signed
      entries.concat(hashes.keys.map { |hash| "#{file}.asc.#{hash}" }) if signed && archived
      entries
    end.sort
  end

  def verify!(repository:, bundle:, aar:, version:)
    prefix = "io/gitee/sandrox/levixel/#{version}/"
    # Only the original 1.5.0 candidate predates the new inventory at this version.
    archived = Gem::Version.new(version) <= Gem::Version.new("1.4.1") ||
      (version == "1.5.0" && Digest::SHA256.file(bundle).hexdigest == "d99c647f11c7fffeb0d651e041ecadedcca5ddade07436d95ea4b0eb97f423cd")
    expected = inventory(version, signed: true, archived: archived)
    archives = [repository, bundle].uniq
    archives.each do |archive|
      entries = command("unzip", "-Z1", archive.to_s).lines.map(&:chomp)
      raise Error, "Duplicate or unsafe Maven ZIP entry" unless
        entries.uniq == entries && entries.all? do |entry|
          entry.match?(/\A[A-Za-z0-9_.\/-]+\z/) &&
            entry.delete_suffix("/").split("/", -1).none? { |part| ["", ".", ".."].include?(part) }
        end
      version_files = entries.select { |name| name.start_with?(prefix) && !name.end_with?("/") }
      raise Error, "Maven archive has an unexpected version file set" unless
        version_files.map { |name| name.delete_prefix(prefix) }.sort == expected
      if archive == bundle || !archived
        raise Error, "Maven ZIP contains files outside the release version" unless
          entries.reject { |name| name.end_with?("/") }.sort == version_files.sort
      end
    end
    Dir.mktmpdir("levixel-maven-signatures-") do |directory|
      payloads(version).each do |file|
        [file, file + ".asc"].each do |name|
          content = command("unzip", "-p", repository.to_s, prefix + name)
          raise Error, "Maven repository and Central bundle differ: #{name}" unless
            repository == bundle || command("unzip", "-p", bundle.to_s, prefix + name) == content
          File.binwrite(File.join(directory, name), content)
          next if !archived && name.end_with?(".asc")
          (archived ? ARCHIVED_HASHES : HASHES).each do |hash, type|
            archives.each do |archive|
              recorded = command("unzip", "-p", archive.to_s, prefix + name + "." + hash).strip
              raise Error, "Maven #{hash} mismatch: #{name}" unless recorded == type.hexdigest(content)
            end
          end
        end
        payload = File.join(directory, file)
        signature = payload + ".asc"
        output = command("gpg", "--batch", "--no-auto-key-retrieve", "--status-fd", "1", "--verify", signature, payload)
        fingerprints = output.lines.each_with_object([]) do |line, result|
          fields = line.split
          result << fields[2] if fields[0, 2] == ["[GNUPG:]", "VALIDSIG"]
        end
        signer = version == "1.0.0" ? "B7D159C354B9EF7318D3544200BE5C219A0DD690" : SIGNER
        raise Error, "Maven signature does not match the release key: #{file}" unless fingerprints == [signer]
      end
      raise Error, "Standalone AAR differs from the signed Maven AAR" unless
        File.binread(aar) == File.binread(File.join(directory, "levixel-#{version}.aar"))
    end
  end
end
