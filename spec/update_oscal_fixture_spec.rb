# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require_relative "../bin/update_oscal_fixture"

RSpec.describe UpdateOscalFixture do
  describe ".with_retry" do
    def attempt_operation(failures:, delays:, messages:, **options)
      calls = 0
      result = described_class.with_retry(
        "operation",
        sleep_fn: ->(delay) { delays << delay },
        log_fn: ->(message) { messages << message },
        **options,
      ) do
        calls += 1
        raise described_class::FetchError, "transient 504" if calls <= failures

        :done
      end
      [result, calls]
    end

    it "returns the block result on the first success" do
      delays = []
      result, calls = attempt_operation(
        failures: 0, delays: delays, messages: [], attempts: 3,
      )

      expect(result).to eq(:done)
      expect([calls, delays]).to eq([1, []])
    end

    it "retries transient failures with exponential backoff" do
      delays = []
      result, calls = attempt_operation(
        failures: 3, delays: delays, messages: [], attempts: 5,
      )

      expect(result).to eq(:done)
      expect([calls, delays]).to eq([4, [1.0, 2.0, 4.0]])
    end

    it "caps the backoff delay and raises after exhausting attempts" do
      delays = []
      expect do
        attempt_operation(
          failures: 5, delays: delays, messages: [],
          attempts: 4, base_delay: 10.0, max_delay: 15.0
        )
      end.to raise_error(
        described_class::FetchError,
        "operation failed after 4 attempts: transient 504",
      )

      expect(delays).to eq([10.0, 15.0, 15.0])
    end

    it "logs each retry with the attempt number and delay" do
      messages = []
      attempt_operation(
        failures: 2, delays: [], messages: messages, attempts: 5,
      )

      expect(messages).to eq(
        [
          "operation failed on attempt 1/5: transient 504; " \
          "retrying in 1.0s",
          "operation failed on attempt 2/5: transient 504; " \
          "retrying in 2.0s",
        ],
      )
    end

    it "rejects a non-positive attempt count" do
      expect do
        described_class.with_retry("operation", attempts: 0) { :unused }
      end.to raise_error(ArgumentError, "attempts must be at least 1")
    end
  end

  describe ".install_snapshot and .compare_snapshots" do
    let(:root) { Dir.mktmpdir("oscal-fixture-spec-") }
    let(:source) { File.join(root, "source") }
    let(:destination) { File.join(root, "destination") }
    let(:schema_rel) { "src/metaschema/schema.xml" }
    let(:catalog_rel) do
      "src/specifications/profile-resolution/requirement-tests/" \
        "catalogs/catalog.xml"
    end

    before do
      FileUtils.mkdir_p(File.dirname(File.join(source, schema_rel)))
      FileUtils.mkdir_p(File.dirname(File.join(source, catalog_rel)))
      File.write(File.join(source, "LICENSE.md"), "license\n")
      File.write(File.join(source, schema_rel), "<schema/>\n")
      File.write(File.join(source, catalog_rel), "<catalog/>\n")
    end

    after do
      FileUtils.remove_entry(root)
    end

    it "reports every vendored file as missing when destination is absent" do
      expect(described_class.compare_snapshots(source, destination))
        .to eq(
          [
            "missing file: LICENSE.md",
            "missing file: #{schema_rel}",
            "missing file: #{catalog_rel}",
          ],
        )
    end

    it "copies the vendored paths and preserves unmanaged files" do
      FileUtils.mkdir_p(destination)
      File.write(File.join(destination, "README.md"), "notes\n")

      described_class.install_snapshot(source, destination)

      expect(described_class.compare_snapshots(source, destination))
        .to be_empty
      expect(File.read(File.join(destination, "README.md"))).to eq("notes\n")
    end

    it "reports unexpected, missing, and changed files" do
      described_class.install_snapshot(source, destination)
      File.write(File.join(destination, "src/metaschema/extra.xml"),
                 "<extra/>\n")
      FileUtils.rm(File.join(destination, schema_rel))
      File.write(File.join(destination, catalog_rel), "<changed/>\n")

      expect(described_class.compare_snapshots(source, destination))
        .to eq(
          [
            "unexpected file: src/metaschema/extra.xml",
            "missing file: #{schema_rel}",
            "content differs: #{catalog_rel}",
          ],
        )
    end

    it "removes stale files from managed directories when reinstalling" do
      described_class.install_snapshot(source, destination)
      stale_path = File.join(destination, "src/metaschema/stale.xml")
      File.write(stale_path, "<stale/>\n")

      described_class.install_snapshot(source, destination)

      expect(File.exist?(stale_path)).to be(false)
      expect(described_class.compare_snapshots(source, destination))
        .to be_empty
    end
  end
end
