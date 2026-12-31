# frozen_string_literal: true

require "spec_helper"
require "json"
require "nokogiri"
require_relative "support/json_schema_validator"

# End-to-end proof vertical: Metaschema XML -> parsed model -> generated
# Ruby/LutaML classes and emitted source -> LML bundle -> XSD and JSON Schema
# -> validation and round-trip. Uses upstream Metaschema fixtures and the
# vendored OSCAL catalog metaschema and catalog instance.
module PipelineEmitted
  MODULE_NAME = "PipelineE2EAllowedValues"
  LOADED = {} # rubocop:disable Style/MutableConstant

  class << self
    def load(source)
      LOADED[MODULE_NAME] ||= evaluate_and_register(source)
    end

    private

    def evaluate_and_register(source)
      TOPLEVEL_BINDING.eval(source) # rubocop:disable Security/Eval
      mod = Object.const_get(MODULE_NAME)
      register = Lutaml::Model::Register.new(MODULE_NAME.downcase.to_sym)
      Lutaml::Model::GlobalRegister.register(register)
      mod.constants.each do |name|
        klass = mod.const_get(name)
        next unless klass.is_a?(Class) &&
          klass < Lutaml::Model::Serializable
        next if klass == mod::Base

        id = name.to_s.gsub(/([A-Z]+)([A-Z][a-z])/, '\1_\2')
          .gsub(/([a-z\d])([A-Z])/, '\1_\2').downcase
        register.register_model(klass, id: id.to_sym)
      end
      mod
    end
  end
end

module PipelineOscalCache
  class << self
    def classes(catalog_path)
      @classes ||= Metaschema::ModelGenerator.generate_from_file(catalog_path)
    end
  end
end

# rubocop:disable-next RSpec/DescribeClass
RSpec.describe "Metaschema to OSCAL end-to-end pipeline" do
  let(:schema_generation_dir) do
    "spec/fixtures/metaschema/test-suite/schema-generation"
  end

  describe "allowed-values vertical" do
    let(:metaschema_path) do
      File.join(
        schema_generation_dir,
        "allowed-values/allowed-values-basic_metaschema.xml",
      )
    end
    let(:pass_xml_path) do
      File.join(
        schema_generation_dir,
        "allowed-values/allowed-values-basic_test_valid_PASS.xml",
      )
    end
    let(:fail_xml_path) do
      File.join(
        schema_generation_dir,
        "allowed-values/allowed-values-basic_test_valid_FAIL.xml",
      )
    end
    let(:pass_json_path) do
      File.join(
        schema_generation_dir,
        "allowed-values/allowed-values-basic_test_valid_PASS.json",
      )
    end
    let(:badvalues_json_path) do
      File.join(
        schema_generation_dir,
        "allowed-values/allowed-values-basic_test_badvalues_FAIL.json",
      )
    end

    it "parses, round-trips, generates classes and validates the instance" do
      xml = File.read(metaschema_path)
      root = Metaschema::Root.from_file(metaschema_path)

      expect(root.schema_name.content.join)
        .to eq("Metaschema Unit Test: allowed values")
      expect(
        root.to_xml(pretty: true, declaration: true, encoding: "utf-8"),
      ).to be_xml_equivalent_to(xml)

      classes = Metaschema::ModelGenerator.generate_from_file(metaschema_path)
      parent_class = classes["Assembly_parent"]
      instance = parent_class.from_xml(File.read(pass_xml_path))

      expect(instance.validate_constraints).to eq([])
      expect(Metaschema::ConstraintValidator.validate_tree(instance)).to eq([])

      bad = parent_class.from_json(File.read(badvalues_json_path))
      errors = Metaschema::ConstraintValidator.validate_tree(bad)
      expect(errors).not_to be_empty
      expect(errors.map(&:message).join).to include("'12'")
    end

    it "emits Ruby source that evaluates and validates like dynamic classes" do
      source = Metaschema::ModelGenerator
        .to_ruby_source(metaschema_path, module_name: PipelineEmitted::MODULE_NAME)
        .values.first
      expect { RubyVM::AbstractSyntaxTree.parse(source) }.not_to raise_error

      mod = PipelineEmitted.load(source)
      parent_class = mod::Parent
      instance = parent_class.from_xml(File.read(pass_xml_path))

      expect(instance.validate_constraints).to eq([])
      expect(parent_class.metaschema_flag_constraints.keys)
        .to eq(["odd-flag"])
    end

    it "exports an LML bundle that materializes back to the same checksum" do
      exporter = Metaschema::LmlModelExporter.export_from_file(metaschema_path)

      expect(exporter.bundle.to_h["lml_bundle"]).to eq(1)
      expect(exporter.model_ids).to include("Parent@default", "Child@default",
                                            "FieldDate@default")
      expect(exporter.verify_materialization.checksum).to eq(exporter.checksum)
      expect(JSON.parse(exporter.to_json)["lml_bundle"]).to eq(1)
    end

    it "validates and rejects the XML instances with the generated XSD" do
      xsd = Metaschema::XsdSchemaGenerator.generate_from_file(metaschema_path)
      schema = Nokogiri::XML::Schema(xsd)

      expect(schema.validate(Nokogiri::XML(File.read(pass_xml_path)))).to eq([])
      expect(schema.validate(Nokogiri::XML(File.read(fail_xml_path))))
        .not_to be_empty
    end

    it "validates and rejects the JSON instances with the generated JSON Schema" do
      schema = Metaschema::JsonSchemaGenerator.generate_from_file(metaschema_path)

      pass_doc = JSON.parse(File.read(pass_json_path))
      bad_doc = JSON.parse(File.read(badvalues_json_path))

      expect(JsonSchemaValidator.validate(pass_doc, schema)).to eq([])
      expect(JsonSchemaValidator.validate(bad_doc, schema)).not_to be_empty
    end
  end

  describe "OSCAL catalog vertical" do
    let(:catalog_path) do
      "spec/fixtures/oscal/src/metaschema/oscal_catalog_metaschema.xml"
    end
    let(:catalog_dir) { File.dirname(catalog_path) }
    let(:catalog_xml_path) do
      "spec/fixtures/oscal/src/specifications/profile-resolution/" \
        "requirement-tests/catalogs/abc-simple_catalog.xml"
    end
    let(:tiny_catalog_path) do
      "spec/fixtures/oscal/src/specifications/profile-resolution/" \
        "requirement-tests/catalogs/xyz-tiny_catalog.xml"
    end

    let(:classes) do
      PipelineOscalCache.classes(catalog_path)
    end
    let(:catalog_class) { classes["Assembly_catalog"] }

    it "generates all imported model classes and round-trips the catalog" do
      expect(classes.keys).to include(
        "Assembly_catalog", "Assembly_metadata", "Assembly_control",
        "Assembly_group", "Assembly_property", "Assembly_link"
      )

      instance = catalog_class.from_xml(File.read(catalog_xml_path))
      json = catalog_class.to_json(instance)
      from_json = catalog_class.from_json(json)
      expect(catalog_class.to_json(from_json)).to eq(json)

      yaml = catalog_class.to_yaml(instance)
      from_yaml = catalog_class.from_yaml(yaml)
      expect(catalog_class.to_yaml(from_yaml)).to eq(yaml)

      xml_out = catalog_class.to_xml(instance, pretty: true,
                                               declaration: true,
                                               encoding: "utf-8")
      reparsed = catalog_class.from_xml(xml_out)
      expect(reparsed.metadata).not_to be_nil
    end

    it "validates upstream OSCAL catalog XML with the generated XSD" do
      xsd = Metaschema::XsdSchemaGenerator.generate_from_file(catalog_path)
      schema = Nokogiri::XML::Schema(xsd)

      expect(schema.validate(Nokogiri::XML(File.read(tiny_catalog_path))))
        .to eq([])
      expect(schema.validate(Nokogiri::XML(File.read(catalog_xml_path))))
        .to eq([])
    end

    it "generates a closed JSON Schema and validates a catalog document" do
      schema = Metaschema::JsonSchemaGenerator.generate_from_file(catalog_path)

      expect(schema["definitions"].keys).to include(
        "catalog", "metadata", "control", "property", "link", "back-matter"
      )
      expect(schema["definitions"]["catalog"]["properties"].keys).to include(
        "uuid", "metadata", "params", "controls", "groups", "back-matter"
      )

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
          "controls" => [{ "id" => "a1", "title" => "Control A1" }],
        },
      }
      expect(JsonSchemaValidator.validate(document, schema)).to eq([])
    end

    it "exports the OSCAL model graph as an LML bundle" do
      exporter = Metaschema::LmlModelExporter.export_from_file(catalog_path)

      expect(exporter.root_ids).to include("Catalog@default")
      expect(exporter.model_ids.length).to be >= 30
      expect(exporter.verify_materialization.checksum).to eq(exporter.checksum)
    end

    it "evaluates the constraint tree on the catalog instance" do
      instance = catalog_class.from_xml(File.read(catalog_xml_path))
      errors = Metaschema::ConstraintValidator.validate_tree(instance)

      expect(errors).to be_an(Array)
      expect(errors).to all(be_a(Metaschema::ConstraintValidator::ConstraintError))
    end
  end

  describe "OSCAL complete model set" do
    let(:complete_path) do
      "spec/fixtures/oscal/src/metaschema/oscal_complete_metaschema.xml"
    end
    let(:expected_roots) do
      %w[catalog mapping-collection profile component-definition
         system-security-plan assessment-plan assessment-results
         plan-of-action-and-milestones]
    end

    it "generates compilable XSD and JSON Schema for all root models" do
      xsd = Metaschema::XsdSchemaGenerator.generate_from_file(complete_path)
      document = Nokogiri::XML(xsd)
      roots = document.xpath(
        "/xs:schema/xs:element/@name",
        "xs" => Metaschema::XsdSchemaGenerator::XS_NS,
      ).map(&:value)
      expect(roots).to match_array(expected_roots)
      expect { Nokogiri::XML::Schema(xsd) }.not_to raise_error

      schema = Metaschema::JsonSchemaGenerator.generate_from_file(complete_path)
      expect(schema["properties"].keys).to include(*expected_roots)
      expect(schema["oneOf"].length).to eq(expected_roots.length)
      expect(schema["definitions"].size).to be >= 100
    end
  end
end
