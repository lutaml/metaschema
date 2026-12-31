#!/usr/bin/env ruby
# frozen_string_literal: true

# Refreshes the vendored OSCAL fixture snapshot in spec/fixtures/oscal from
# the pinned upstream commit. The upstream OSCAL repository declares nested
# submodules under build/ (including schxslt on codeberg.org) that the specs
# never use; vendoring the required files keeps recursive CI checkouts
# deterministic and independent of third-party hosts.
#
# Usage:
#   bin/update_oscal_fixture.rb          # refresh spec/fixtures/oscal
#   bin/update_oscal_fixture.rb --check  # verify the snapshot matches upstream

require "digest"
require "fileutils"
require "open3"
require "pathname"
require "tmpdir"

module UpdateOscalFixture
  REPOSITORY = "https://github.com/usnistgov/OSCAL.git"
  COMMIT = "61507e06abdb2ae68094d015c2ec3ab8ce48694a"
  SPARSE_PATHS = [
    "src/metaschema",
    "src/specifications/profile-resolution/requirement-tests/catalogs",
  ].freeze
  VENDORED_PATHS = ["LICENSE.md", *SPARSE_PATHS].freeze
  DESTINATION = File.expand_path("../spec/fixtures/oscal", __dir__)

  DEFAULT_ATTEMPTS = 5
  DEFAULT_BASE_DELAY = 1.0
  MAX_DELAY = 16.0

  class FetchError < StandardError; end

  module_function

  def with_retry(label, attempts: DEFAULT_ATTEMPTS,
                 base_delay: DEFAULT_BASE_DELAY, max_delay: MAX_DELAY,
                 sleep_fn: ->(seconds) { sleep(seconds) },
                 log_fn: ->(message) { warn(message) })
    attempts = positive_attempts(attempts)
    attempts.times do |index|
      return yield
    rescue StandardError => e
      if last_attempt?(index, attempts)
        raise FetchError, failure_message(label, attempts, e)
      end

      delay = backoff_delay(index, base_delay, max_delay)
      log_fn.call(retry_message(label, index, attempts, e, delay))
      sleep_fn.call(delay)
    end
  end

  def positive_attempts(attempts)
    attempts = Integer(attempts)
    raise ArgumentError, "attempts must be at least 1" if attempts < 1

    attempts
  end

  def last_attempt?(index, attempts)
    index == attempts - 1
  end

  def backoff_delay(index, base_delay, max_delay)
    [base_delay * (2**index), max_delay].min
  end

  def failure_message(label, attempts, error)
    "#{label} failed after #{attempts} attempts: #{error.message}"
  end

  def retry_message(label, index, attempts, error, delay)
    "#{label} failed on attempt #{index + 1}/#{attempts}: #{error.message}; " \
      "retrying in #{format('%.1f', delay)}s"
  end

  def stage_snapshot(attempts: DEFAULT_ATTEMPTS,
                     base_delay: DEFAULT_BASE_DELAY, max_delay: MAX_DELAY,
                     sleep_fn: ->(seconds) { sleep(seconds) },
                     log_fn: ->(message) { warn(message) })
    with_retry(
      "Fetching OSCAL@#{COMMIT[0, 12]}",
      attempts: attempts,
      base_delay: base_delay,
      max_delay: max_delay,
      sleep_fn: sleep_fn,
      log_fn: log_fn,
    ) do
      dir = Dir.mktmpdir("oscal-fixture-")
      begin
        checkout_commit(dir)
      rescue StandardError
        FileUtils.remove_entry(dir)
        raise
      end
      dir
    end
  end

  def checkout_commit(dir)
    run_git(dir, "init", "-q")
    run_git(dir, "remote", "add", "origin", REPOSITORY)
    run_git(dir, "fetch", "-q", "--depth=1", "--filter=blob:none",
            "origin", COMMIT)
    run_git(dir, "sparse-checkout", "init", "--cone")
    run_git(dir, "sparse-checkout", "set", *SPARSE_PATHS)
    run_git(dir, "checkout", "-q", "FETCH_HEAD")
  end

  def run_git(dir, *args)
    stdout, stderr, status = Open3.capture3("git", *args, chdir: dir)
    return stdout if status.success?

    output = stderr.strip
    output = stdout.strip if output.empty?
    raise FetchError, "git #{args.join(' ')} failed with exit status " \
                      "#{status.exitstatus}: #{output}"
  end

  def install_snapshot(source, destination = DESTINATION)
    VENDORED_PATHS.each do |path|
      source_path = File.join(source, path)
      unless File.exist?(source_path)
        raise FetchError, "missing staged path: #{path}"
      end

      target = File.join(destination, path)
      FileUtils.rm_rf(target)
      FileUtils.mkdir_p(File.dirname(target))
      FileUtils.cp_r(source_path, target)
    end
  end

  def snapshot_entries(root, required: true)
    VENDORED_PATHS.each_with_object({}) do |path, entries|
      absolute = File.join(root, path)
      unless File.exist?(absolute)
        raise FetchError, "missing path #{path} under #{root}" if required

        next
      end

      files_under(absolute).each do |file|
        entries[relative_path(root, file)] = Digest::SHA256.file(file).hexdigest
      end
    end
  end

  def files_under(path)
    return [path] unless File.directory?(path)

    all = Dir.glob(File.join(path, "**", "*"), File::FNM_DOTMATCH)
    all.select { |file| File.file?(file) }
  end

  def relative_path(root, file)
    Pathname.new(file).relative_path_from(Pathname.new(root)).to_s
  end

  def compare_snapshots(source, destination = DESTINATION)
    expected = snapshot_entries(source)
    actual = snapshot_entries(destination, required: false)
    (expected.keys | actual.keys).sort.filter_map do |path|
      if !expected.key?(path)
        "unexpected file: #{path}"
      elsif !actual.key?(path)
        "missing file: #{path}"
      elsif expected[path] != actual[path]
        "content differs: #{path}"
      end
    end
  end

  def refresh(destination: DESTINATION, **retry_options)
    staged = stage_snapshot(**retry_options)
    begin
      install_snapshot(staged, destination)
      problems = compare_snapshots(staged, destination)
      unless problems.empty?
        raise FetchError, "snapshot verification failed: #{problems.join('; ')}"
      end
    ensure
      FileUtils.remove_entry(staged)
    end
  end

  def check(destination: DESTINATION, **retry_options)
    staged = stage_snapshot(**retry_options)
    begin
      compare_snapshots(staged, destination)
    ensure
      FileUtils.remove_entry(staged)
    end
  end

  def run(argv)
    if argv == ["--check"]
      check_and_report
    elsif argv.empty?
      refresh_and_report
    else
      raise ArgumentError, "usage: #{File.basename($PROGRAM_NAME)} [--check]"
    end
  rescue ArgumentError, FetchError => e
    warn "Error: #{e.message}"
    exit 1
  end

  def check_and_report
    problems = check
    if problems.empty?
      puts "spec/fixtures/oscal matches OSCAL@#{COMMIT[0, 12]}"
    else
      warn "spec/fixtures/oscal differs from OSCAL@#{COMMIT[0, 12]}:"
      problems.each { |problem| warn "  #{problem}" }
      exit 1
    end
  end

  def refresh_and_report
    refresh
    puts "Updated spec/fixtures/oscal from OSCAL@#{COMMIT[0, 12]}"
  end
end

if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
  UpdateOscalFixture.run(ARGV)
end
