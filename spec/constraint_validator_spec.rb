# frozen_string_literal: true

require "spec_helper"

RSpec.describe Metaschema::ConstraintValidator do
  def schema_generation_dir
    "spec/fixtures/metaschema/test-suite/schema-generation"
  end

  describe "flag and field allowed-values on a generated model" do
    let(:metaschema_path) do
      File.join(
        schema_generation_dir,
        "allowed-values/allowed-values-basic_metaschema.xml",
      )
    end

    let(:classes) do
      Metaschema::ModelGenerator.generate_from_file(metaschema_path)
    end

    let(:parent_class) { classes["Assembly_parent"] }

    it "validates the upstream PASS XML instance without errors" do
      xml = File.read(
        File.join(
          schema_generation_dir,
          "allowed-values/allowed-values-basic_test_valid_PASS.xml",
        ),
      )
      instance = parent_class.from_xml(xml)

      expect(instance.validate_constraints).to eq([])
      expect(described_class.validate_tree(instance)).to eq([])
    end

    it "reports the flag allowed-values violation for the upstream FAIL JSON" do
      json = File.read(
        File.join(
          schema_generation_dir,
          "allowed-values/allowed-values-basic_test_badvalues_FAIL.json",
        ),
      )
      instance = parent_class.from_json(json)

      errors = described_class.validate_tree(instance)
      messages = errors.map(&:message)

      expect(messages.any? { |message| message.include?("'12'") }).to be(true)
      expect(messages.any? { |message| message.include?("'3'") }).to be(true)
    end

    it "exposes flag constraints on the class" do
      expect(parent_class.metaschema_flag_constraints.keys).to eq(["odd-flag"])
      expect(classes["Assembly_child"].metaschema_flag_constraints.keys)
        .to eq(["even-flag"])
    end
  end

  describe "matches constraints" do
    let(:regex_constraint) do
      Metaschema::DefineFlagConstraintsType.new(
        matches: [
          Metaschema::MatchesConstraintType.new(
            regex: "\\A[a-z]+\\z", level: "ERROR",
          ),
        ],
      )
    end

    let(:datatype_constraint) do
      Metaschema::DefineFlagConstraintsType.new(
        matches: [
          Metaschema::MatchesConstraintType.new(
            datatype: "positive-integer", level: "ERROR",
          ),
        ],
      )
    end

    it "accepts a value matching the regex" do
      expect(described_class.new.validate("abc", regex_constraint)).to eq([])
    end

    it "rejects a value not matching the regex" do
      errors = described_class.new.validate("ABC", regex_constraint)

      expect(errors.map(&:constraint_type)).to eq([:matches])
    end

    it "validates a matching datatype" do
      expect(described_class.new.validate("12", datatype_constraint)).to eq([])
    end

    it "rejects a value not matching the datatype" do
      errors = described_class.new.validate("0", datatype_constraint)

      expect(errors.map(&:constraint_type)).to eq([:matches])
    end
  end

  describe "has-cardinality and is-unique constraints" do
    let(:metaschema_path) do
      File.join(
        schema_generation_dir,
        "allowed-values/allowed-values-basic_metaschema.xml",
      )
    end

    let(:parent_class) do
      Metaschema::ModelGenerator
        .generate_from_file(metaschema_path)["Assembly_parent"]
    end

    let(:instance) do
      parent_class.from_xml(
        File.read(
          File.join(
            schema_generation_dir,
            "allowed-values/allowed-values-basic_test_valid_PASS.xml",
          ),
        ),
      )
    end

    it "counts simple child collections for has-cardinality" do
      constraint = Metaschema::DefineAssemblyConstraintsType.new(
        has_cardinality: [
          Metaschema::TargetedHasCardinalityConstraintType.new(
            target: "child", min_occurs: 2, level: "ERROR",
          ),
        ],
      )

      expect(described_class.new.validate(instance, constraint)).to eq([])
    end

    it "reports too few child instances" do
      constraint = Metaschema::DefineAssemblyConstraintsType.new(
        has_cardinality: [
          Metaschema::TargetedHasCardinalityConstraintType.new(
            target: "child", min_occurs: 5, level: "ERROR",
          ),
        ],
      )
      errors = described_class.new.validate(instance, constraint)

      expect(errors.map(&:constraint_type)).to eq([:has_cardinality])
    end

    it "reports duplicate key tuples for is-unique" do
      constraint = Metaschema::DefineAssemblyConstraintsType.new(
        is_unique: [
          Metaschema::TargetedKeyConstraintType.new(
            target: "child", level: "ERROR",
            key_field: [Metaschema::KeyField.new(target: "@even-flag")]
          ),
        ],
      )

      expect(described_class.new.validate(instance, constraint)).to eq([])

      instance.child[1].even_flag = instance.child[0].even_flag
      errors = described_class.new.validate(instance, constraint)

      expect(errors.map(&:constraint_type)).to eq([:is_unique])
    end

    it "evaluates a union of simple targets in has-cardinality" do
      constraint = Metaschema::DefineAssemblyConstraintsType.new(
        has_cardinality: [
          Metaschema::TargetedHasCardinalityConstraintType.new(
            target: "child|field-date", min_occurs: 1, level: "ERROR",
          ),
        ],
      )

      expect(described_class.new.validate(instance, constraint)).to eq([])
    end
  end

  describe "OSCAL catalog instance" do
    it "evaluates all tree constraints without raising" do
      catalog_path =
        "spec/fixtures/oscal/src/metaschema/oscal_catalog_metaschema.xml"
      catalog_xml = File.read(
        "spec/fixtures/oscal/src/specifications/profile-resolution/" \
        "requirement-tests/catalogs/abc-simple_catalog.xml",
      )
      root_class = Metaschema::ModelGenerator
        .generate_from_file(catalog_path)["Assembly_catalog"]
      instance = root_class.from_xml(catalog_xml)

      errors = described_class.validate_tree(instance)

      expect(errors).to be_an(Array)
      expect(errors).to all(be_a(described_class::ConstraintError))
    end
  end
end
