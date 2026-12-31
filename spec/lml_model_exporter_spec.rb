# frozen_string_literal: true

require "spec_helper"
require "json"

RSpec.describe Metaschema::LmlModelExporter do
  let(:metaschema_path) do
    "spec/fixtures/metaschema/test-suite/schema-generation/" \
      "allowed-values/allowed-values-basic_metaschema.xml"
  end

  describe "exporting the allowed-values module" do
    let(:exporter) { described_class.export_from_file(metaschema_path) }

    it "produces a version-1 LML bundle with the root model" do
      expect(exporter.bundle.to_h["lml_bundle"]).to eq(1)
      expect(exporter.root_ids).to eq(["Parent@default"])
      expect(exporter.model_ids).to include(
        "Parent@default", "Child@default", "FieldDate@default"
      )
    end

    it "pins a sha256 checksum over the canonical bundle" do
      expect(exporter.checksum).to match(/\Asha256:[0-9a-f]{64}\z/)
      expect(JSON.parse(exporter.to_json)["lml_bundle"]).to eq(1)
    end

    it "is deterministic across exports" do
      second = described_class.export_from_file(metaschema_path)

      expect(second.checksum).to eq(exporter.checksum)
      expect(second.to_json).to eq(exporter.to_json)
    end

    it "materializes through import_bundle and re-exports the same checksum" do
      classes = exporter.import_bundle

      expect(classes.keys).to match_array(exporter.model_ids)
      expect(exporter.verify_materialization.checksum).to eq(exporter.checksum)
    end
  end

  describe "root selection" do
    it "accepts explicit root class keys" do
      exporter = described_class.export_from_file(
        metaschema_path, roots: ["Assembly_child"]
      )

      expect(exporter.root_ids).to eq(["Child@default"])
    end

    it "rejects an unknown root class key" do
      expect do
        described_class.export_from_file(metaschema_path, roots: ["Nope"])
      end.to raise_error(Metaschema::Error, /unknown generated class key/)
    end
  end
end
