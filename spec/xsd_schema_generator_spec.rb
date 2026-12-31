# frozen_string_literal: true

require "spec_helper"
require "nokogiri"

module XsdSchemaGeneratorSpecCache
  class << self
    def catalog_xml(catalog_path)
      @catalog_xml ||= Nokogiri::XML(catalog_source(catalog_path))
    end

    def catalog_schema(catalog_path)
      @catalog_schema ||= Nokogiri::XML::Schema(catalog_source(catalog_path))
    end

    def catalog_source(catalog_path)
      @catalog_source ||= Metaschema::XsdSchemaGenerator.generate_from_file(
        catalog_path,
      )
    end
  end
end

RSpec.describe Metaschema::XsdSchemaGenerator do
  def schema_generation_dir
    "spec/fixtures/metaschema/test-suite/schema-generation"
  end

  def compile_xsd(xsd)
    Nokogiri::XML::Schema(xsd)
  end

  def xsd_for(metaschema_path)
    described_class.generate_from_file(metaschema_path)
  end

  def named_types(document)
    document.xpath(
      "//xs:complexType[contains(@name, '-ASSEMBLY') or " \
      "contains(@name, '-FIELD')]/@name | " \
      "//xs:simpleType[contains(@name, '-FIELD')]/@name",
      "xs" => Metaschema::XsdSchemaGenerator::XS_NS,
    ).map(&:value).sort
  end

  def root_element_names(document)
    document.xpath(
      "/xs:schema/xs:element/@name",
      "xs" => Metaschema::XsdSchemaGenerator::XS_NS,
    ).map(&:value).sort
  end

  describe "allowed-values fixture" do
    let(:metaschema_path) do
      File.join(
        schema_generation_dir,
        "allowed-values/allowed-values-basic_metaschema.xml",
      )
    end

    let(:xsd) { xsd_for(metaschema_path) }
    let(:document) { Nokogiri::XML(xsd) }

    it "emits a root element for the root assembly" do
      root = document.at_xpath("/xs:schema/xs:element[@name='parent']",
                               "xs" => Metaschema::XsdSchemaGenerator::XS_NS)

      expect(root).not_to be_nil
      expect(root["type"]).to end_with("-parent-ASSEMBLY")
    end

    it "emits datatype restrictions with the allowed-values enumeration" do
      field_type = document.at_xpath(
        "//xs:simpleType[contains(@name, '-field-date-FIELD')]",
        "xs" => Metaschema::XsdSchemaGenerator::XS_NS,
      )

      expect(field_type).not_to be_nil
      enums = field_type.xpath(".//xs:enumeration/@value",
                               "xs" => Metaschema::XsdSchemaGenerator::XS_NS)
      expect(enums.map(&:value)).to eq(%w[2020-01-01 2020-02-29 2020-07-04])
    end

    it "validates the upstream PASS XML instance" do
      pass_xml = File.read(
        File.join(
          schema_generation_dir,
          "allowed-values/allowed-values-basic_test_valid_PASS.xml",
        ),
      )
      errors = compile_xsd(xsd).validate(Nokogiri::XML(pass_xml))

      expect(errors).to eq([])
    end

    it "rejects the upstream FAIL XML instance" do
      fail_xml = File.read(
        File.join(
          schema_generation_dir,
          "allowed-values/allowed-values-basic_test_valid_FAIL.xml",
        ),
      )
      errors = compile_xsd(xsd).validate(Nokogiri::XML(fail_xml))

      expect(errors).not_to be_empty
    end
  end

  {
    "datatypes/charstrings_metaschema.xml" => {
      pass: ["datatypes/charstrings_test_okay_PASS.xml"],
      fail: [],
    },
    "dates-times/datatypes-date_metaschema.xml" => {
      pass: ["dates-times/datatypes-date_test_valid_PASS.xml"],
      fail: ["dates-times/datatypes-date_test_fancy_FAIL.xml"],
    },
    "dates-times/datatypes-datetime_metaschema.xml" => {
      pass: [
        "dates-times/datatypes-datetime_test_valid_PASS.xml",
        "dates-times/datatypes-datetime_test_working_PASS.xml",
      ],
      fail: [
        "dates-times/datatypes-datetime_test_various_FAIL.xml",
        "dates-times/datatypes-datetime_test_working_FAIL.xml",
      ],
    },
    "dates-times/datatypes-datetime-no-tz_metaschema.xml" => {
      pass: ["dates-times/datatypes-datetime-notz_test_valid_PASS.xml"],
      fail: ["dates-times/datatypes-datetime-notz_test_various_FAIL.xml"],
    },
    "token/datatypes-token_metaschema.xml" => {
      pass: [],
      fail: ["token/datatype-token-test-FAIL.xml"],
    },
  }.each do |metaschema_relative, cases|
    describe metaschema_relative do
      let(:metaschema_path) do
        File.join(schema_generation_dir, metaschema_relative)
      end
      let(:schema) { compile_xsd(xsd_for(metaschema_path)) }

      cases[:pass].each do |xml_relative|
        it "validates #{File.basename(xml_relative)}" do
          xml = File.read(File.join(schema_generation_dir, xml_relative))
          errors = schema.validate(Nokogiri::XML(xml))

          expect(errors).to eq([])
        end
      end

      cases[:fail].each do |xml_relative|
        it "rejects #{File.basename(xml_relative)}" do
          xml = File.read(File.join(schema_generation_dir, xml_relative))
          errors = schema.validate(Nokogiri::XML(xml))

          expect(errors).not_to be_empty
        end
      end
    end
  end

  describe "upstream target XSD structural agreement" do
    [
      "allowed-values/allowed-values-basic",
      "flag/flag-basic",
      "group-as/group-as-array-bounded",
      "choice/choice-multiple",
      "collapsible/collapsible",
      "json-value-key/json-value-key-field",
      "token/datatypes-token",
    ].each do |fixture|
      it "matches root elements and named types for #{File.basename(fixture)}" do
        metaschema_path = File.join(
          schema_generation_dir, "#{fixture}_metaschema.xml"
        )
        target_path = File.join(
          schema_generation_dir,
          File.dirname(fixture),
          "target",
          "#{File.basename(fixture)}_metaschema-xmlschema.xsd",
        )
        ours = Nokogiri::XML(xsd_for(metaschema_path))
        target = Nokogiri::XML(File.read(target_path))

        expect(named_types(ours)).to eq(named_types(target))
        expect(root_element_names(ours)).to eq(root_element_names(target))
      end
    end
  end

  describe "group-as and occurrence bounds" do
    let(:metaschema_path) do
      File.join(
        schema_generation_dir,
        "group-as/group-as-array-bounded_metaschema.xml",
      )
    end

    it "emits minOccurs and maxOccurs from the field reference" do
      document = Nokogiri::XML(xsd_for(metaschema_path))
      prop = document.at_xpath(
        "//xs:element[@name='prop']",
        "xs" => Metaschema::XsdSchemaGenerator::XS_NS,
      )

      expect(prop["minOccurs"]).to eq("2")
      expect(prop["maxOccurs"]).to eq("3")
    end
  end

  describe "modular metaschema resolution" do
    let(:metaschema_path) do
      File.join(
        schema_generation_dir,
        "local-declarations/modular_metaschema.xml",
      )
    end

    it "emits types from imported modules" do
      document = Nokogiri::XML(xsd_for(metaschema_path))
      types = document.xpath("//xs:complexType/@name",
                             "xs" => Metaschema::XsdSchemaGenerator::XS_NS)
        .map(&:value)

      expect(types.any? { |name| name.include?("module-assembly") }).to be(true)
    end
  end

  describe "OSCAL catalog" do
    let(:catalog_path) do
      "spec/fixtures/oscal/src/metaschema/oscal_catalog_metaschema.xml"
    end
    let(:catalog_xml) do
      File.read(
        "spec/fixtures/oscal/src/specifications/profile-resolution/" \
        "requirement-tests/catalogs/abc-simple_catalog.xml",
      )
    end
    let(:catalog_document) do
      XsdSchemaGeneratorSpecCache.catalog_xml(catalog_path)
    end

    it "validates the upstream abc-simple catalog XML" do
      schema = XsdSchemaGeneratorSpecCache.catalog_schema(catalog_path)
      errors = schema.validate(Nokogiri::XML(catalog_xml))

      expect(errors).to eq([])
    end

    it "uses the definition use-name for XML elements" do
      document = catalog_document
      elements = document.xpath("//xs:element/@name",
                                "xs" => Metaschema::XsdSchemaGenerator::XS_NS)
        .map(&:value)

      expect(elements).to include("prop")
      expect(elements).not_to include("property")
      expect(elements).to include("metadata")
      expect(elements).to include("control")
    end
  end
end
