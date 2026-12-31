#!/usr/bin/env ruby
# frozen_string_literal: true

# Optional Rust-lane check: feeds an LML bundle exported by LmlModelExporter
# to the lutaml-rs CLI, generates Rust models from it, then runs the CLI's
# pinned-manifest check. The lutaml-rs binary is an external tool; point at
# it with --lutaml-rs PATH or LUTAML_RS_BIN. Nothing is installed or built by
# this script.
#
# Usage:
#   bin/rust_lane_check.rb BUNDLE_JSON --lutaml-rs /path/to/lutaml-rs
#   bin/rust_lane_check.rb BUNDLE_JSON --lutaml-rs /path/to/lutaml-rs --out DIR
#
# Output: JSON object with the manifest digest, generated file list and check
# status. Exits non-zero when generation or verification fails.

require "fileutils"
require "json"
require "open3"
require "optparse"
require "tmpdir"

module RustLaneCheck
  DIGEST_PATTERN = /sha256:[0-9a-f]{64}/

  module_function

  def run(bundle_path, binary:, out_dir:, bindings: nil)
    unless File.file?(bundle_path)
      raise ArgumentError, "bundle not found: #{bundle_path}"
    end

    FileUtils.mkdir_p(out_dir)
    generated_dir = File.join(out_dir, "generated")
    FileUtils.mkdir_p(generated_dir)

    generate_args = ["generate", "--input", bundle_path, "--output",
                     generated_dir]
    generate_args += ["--bindings", bindings] if bindings
    generate_out, generate_err, generate_status = Open3.capture3(
      binary, *generate_args
    )
    unless generate_status.success?
      raise "lutaml-rs generate failed (#{generate_status.exitstatus}): " \
            "#{generate_err}#{generate_out}"
    end

    digest = generate_out[DIGEST_PATTERN] ||
      generate_err[DIGEST_PATTERN] ||
      generate_out.strip[/[0-9a-f]{64}/]&.prepend("sha256:")
    unless digest
      raise "lutaml-rs generate printed no manifest digest: #{generate_out}"
    end

    check_args = ["check", "--input", bundle_path, "--output", generated_dir,
                  "--manifest-sha256", digest]
    check_args += ["--bindings", bindings] if bindings
    check_out, check_err, check_status = Open3.capture3(binary, *check_args)
    result = {
      "lutaml_rs" => binary,
      "bundle" => bundle_path,
      "manifest_sha256" => digest,
      "check_ok" => check_status.success?,
      "generate_stdout" => generate_out.strip,
      "generate_stderr" => generate_err.strip,
      "check_stdout" => check_out.strip,
      "check_stderr" => check_err.strip,
      "generated_files" => Dir.glob(File.join(generated_dir, "**", "*"))
        .select { |path| File.file?(path) }
        .map { |path| path.sub("#{generated_dir}/", "") }
        .sort,
    }
    raise "lutaml-rs check failed: #{check_err}#{check_out}" unless check_status.success?

    result
  end
end

if $PROGRAM_NAME == __FILE__
  binary = ENV.fetch("LUTAML_RS_BIN", nil)
  out_dir = nil
  bindings = nil
  parser = OptionParser.new do |opts|
    opts.banner = "Usage: bin/rust_lane_check.rb BUNDLE_JSON --lutaml-rs PATH"
    opts.on("--lutaml-rs PATH", "Path to the lutaml-rs CLI binary") do |path|
      binary = path
    end
    opts.on("--out DIR", "Output directory (default: a new tmpdir)") do |dir|
      out_dir = dir
    end
    opts.on("--bindings FILE", "Trusted value-type bindings JSON") do |file|
      bindings = file
    end
  end
  parser.parse!(ARGV)
  bundle_path = ARGV.first
  abort(parser.banner) unless bundle_path && binary

  out_dir ||= Dir.mktmpdir("lutaml-rs-lane-")
  result = RustLaneCheck.run(bundle_path, binary: binary, out_dir: out_dir,
                                          bindings: bindings)
  puts JSON.pretty_generate(result)
end
