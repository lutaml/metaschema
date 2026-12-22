# frozen_string_literal: true

require "spec_helper"
require "pathname"

RSpec.describe Metaschema do
  fixtures_dir = Pathname.new(__dir__).join("fixtures")

  describe "XML round-trip conversion" do
    xml_files = Dir[fixtures_dir.join(
      "metaschema/test-suite/schema-generation", "**", "*_metaschema.xml"
    )] +
      Dir[fixtures_dir.join("metaschema/examples", "*.xml")] +
      Dir[fixtures_dir.join("metaschema/worked-examples", "**",
                            "*.xml")]

    # xml_files = [
    #   "spec/fixtures/metaschema/test-suite/schema-generation/allowed-values/allowed-values-basic_metaschema.xml",
    # # add more later
    # ]

    def check_parsed_content(parsed, reparsed)
      %i[
        schema_name
        schema_version
        short_name
        namespace
        json_base_uri
      ].each do |element|
        expect(reparsed.send(element)).to eq(parsed.send(element))
      end
    end

    xml_files.each do |file_path|
      context "with file #{Pathname.new(file_path).relative_path_from(fixtures_dir)}" do
        # context "with file #{file_path}" do
        let(:xml_string) { File.read(file_path) }

        it "provides identical attribute access" do
          parsed = Metaschema::Root.from_xml(xml_string)
          generated = parsed.to_xml(
            pretty: true,
            declaration: true,
            encoding: "utf-8",
          )
          reparsed = Metaschema::Root.from_xml(generated)

          check_parsed_content(parsed, reparsed)
        end

        it "performs lossless round-trip conversion" do
          parsed = Metaschema::Root.from_xml(xml_string)
          generated = parsed.to_xml(
            pretty: true,
            declaration: true,
            encoding: "utf-8",
          )

          # Processing instructions (xml-model, xml-stylesheet) are preserved
          # by moxml, so the original is compared as-is.
          expect(generated).to be_xml_equivalent_to(xml_string)
        end
      end
    end
  end
end
