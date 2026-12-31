# frozen_string_literal: true

require "spec_helper"
require "json"
require "tmpdir"
require "fileutils"
require_relative "../bin/rust_lane_check"

# Optional cross-runtime check. The Rust lane is driven by the external
# lutaml-rs CLI, which is not vendored in this repository. Set
# LUTAML_RS_BIN to its executable to run this example; without it the
# example is reported as skipped.
# rubocop:disable-next RSpec/DescribeClass
RSpec.describe "lutaml-rs Rust lane" do
  # flag-basic generates a hook-free model graph, which is what the
  # lutaml-rs generator accepts today. Field-bearing modules (allowed-values,
  # OSCAL) emit JSON serialization hooks that lutaml-rs refuses; see
  # docs/metaschema-pipeline.adoc.
  let(:metaschema_path) do
    "spec/fixtures/metaschema/test-suite/schema-generation/" \
      "flag/flag-basic_metaschema.xml"
  end
  let(:binary) { ENV.fetch("LUTAML_RS_BIN", nil) }

  before do
    if binary.nil? || binary.empty? || !File.executable?(binary)
      skip "set LUTAML_RS_BIN to the lutaml-rs CLI binary to run the Rust lane"
    end
  end

  it "generates and verifies Rust models from the exported LML bundle" do
    exporter = Metaschema::LmlModelExporter.export_from_file(metaschema_path)
    Dir.mktmpdir("metaschema-rust-lane-") do |dir|
      bundle_path = File.join(dir, "flag-basic.lml.json")
      File.write(bundle_path, exporter.to_json)

      result = RustLaneCheck.run(
        bundle_path,
        binary: binary,
        out_dir: File.join(dir, "rust"),
      )

      expect(result["check_ok"]).to be(true)
      expect(result["manifest_sha256"]).to match(/\Asha256:[0-9a-f]{64}\z/)
      expect(result["generated_files"]).to include("models.rs", "mod.rs",
                                                   "manifest.json")
      models = File.read(
        File.join(dir, "rust", "generated", "models.rs"),
      )
      expect(models).to include("pub struct Parent")
    end
  end
end
