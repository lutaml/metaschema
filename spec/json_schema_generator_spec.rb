# frozen_string_literal: true

require "spec_helper"
require_relative "support/json_schema_validator"

module JsonSchemaGeneratorSpecFixtures
  ROOT = "spec/fixtures/metaschema/test-suite/schema-generation"

  # Upstream fixtures that are stale relative to their own metaschema are
  # listed here with the reason rather than silently skipped.
  STALE = {
    "datatypes/datatypes-token_test_valid_PASS.json" =>
      "fixture uses property 'token-field' while the metaschema groups as " \
      "'token-fields', and includes U+00B7 which is not a token character",
  }.freeze

  module_function

  def pairs
    Dir[File.join(ROOT, "**", "*_metaschema.xml")].flat_map do |metaschema|
      directory = File.dirname(metaschema)
      base = File.basename(metaschema, ".xml").delete_suffix("_metaschema")
      prefixes = [base]
      prefixes << base.sub(/-no-tz\z/, "-notz") if base.end_with?("-no-tz")
      tests = Dir[File.join(directory, "*.json")].reject do |path|
        path.include?("/target/") ||
          File.basename(path).end_with?("json-schema.json")
      end
      tests = tests.select do |path|
        name = File.basename(path)
        relative = path.delete_prefix("#{ROOT}/")
        prefixes.any? { |prefix| name.start_with?("#{prefix}_test_") } &&
          !STALE.key?(relative)
      end
      tests.map { |test| [metaschema, test] }
    end
  end
end

module JsonSchemaGeneratorSpecCache
  class << self
    def oscal_schema(catalog_path)
      @oscal_schema ||= Metaschema::JsonSchemaGenerator.generate_from_file(
        catalog_path,
      )
    end
  end
end

RSpec.describe Metaschema::JsonSchemaGenerator do
  JsonSchemaGeneratorSpecFixtures.pairs.each do |metaschema_path, test_path|
    label = "#{File.basename(metaschema_path)} validates #{File.basename(test_path)}"

    it label do
      expected =
        File.basename(test_path).end_with?("_PASS.json") ? :pass : :fail
      schema = described_class.generate_from_file(metaschema_path)
      document = JSON.parse(File.read(test_path))
      errors = JsonSchemaValidator.validate(document, schema)

      if expected == :pass
        expect(errors).to eq([])
      else
        expect(errors).not_to be_empty
      end
    end
  end

  describe "OSCAL catalog schema" do
    let(:catalog_path) do
      "spec/fixtures/oscal/src/metaschema/oscal_catalog_metaschema.xml"
    end

    let(:schema) { JsonSchemaGeneratorSpecCache.oscal_schema(catalog_path) }

    it "closes imports into one definitions table" do
      expect(schema["definitions"].keys).to include(
        "catalog", "metadata", "property", "link", "control", "parameter",
        "group", "part", "back-matter"
      )
    end

    it "wraps the catalog root property" do
      expect(schema["properties"].keys).to include("catalog", "$schema")
      expect(schema["required"]).to eq(["catalog"])
      expect(schema["additionalProperties"]).to be(false)
    end

    it "uses OSCAL JSON property names and required flags" do
      catalog = schema["definitions"]["catalog"]

      expect(catalog["properties"].keys).to include(
        "uuid", "metadata", "params", "controls", "groups", "back-matter"
      )
      expect(catalog["required"]).to include("uuid", "metadata")
      expect(catalog["properties"]["controls"]["type"]).to eq("array")
      expect(catalog["properties"]["controls"]["minItems"]).to eq(1)
    end

    it "accepts a minimal OSCAL catalog JSON document" do
      document = {
        "$schema" => "oscal_catalog_schema.json",
        "catalog" => {
          "uuid" => "6c5149e8-f3a6-437c-8035-025e9b5fc0bf",
          "metadata" => {
            "title" => "Alphabet Catalog",
            "last-modified" => "2020-05-30T14:51:41.185-04:00",
            "version" => "1.0",
            "oscal-version" => "1.0.0",
          },
          "controls" => [
            { "id" => "a1", "title" => "Control A1" },
          ],
        },
      }

      expect(JsonSchemaValidator.validate(document, schema)).to eq([])
    end

    it "rejects a catalog missing its required uuid" do
      document = {
        "catalog" => {
          "metadata" => {
            "title" => "Alphabet Catalog",
            "last-modified" => "2020-05-30T14:51:41.185-04:00",
            "version" => "1.0",
            "oscal-version" => "1.0.0",
          },
        },
      }

      expect(JsonSchemaValidator.validate(document, schema)).not_to be_empty
    end
  end

  describe "allowed-values and numeric enums" do
    let(:allowed_path) do
      File.join(
        JsonSchemaGeneratorSpecFixtures::ROOT,
        "allowed-values/allowed-values-basic_metaschema.xml",
      )
    end

    let(:flag_path) do
      File.join(
        JsonSchemaGeneratorSpecFixtures::ROOT,
        "flag/flag-basic_metaschema.xml",
      )
    end

    it "coerces integer allowed-values to JSON numbers" do
      schema = described_class.generate_from_file(allowed_path)
      odd_flag = schema["definitions"]["parent"]["properties"]["odd-flag"]

      expect(odd_flag["type"]).to eq("integer")
      expect(odd_flag["enum"]).to eq([1, 3, 5, 7, 9, 11])
    end

    it "coerces decimal allowed-values to JSON numbers" do
      schema = described_class.generate_from_file(flag_path)
      constrained = schema["definitions"]["parent"]["properties"]["flag-constrained"]

      expect(constrained["type"]).to eq("number")
      expect(constrained["enum"]).to eq([1.0, 1.1])
    end
  end
end
