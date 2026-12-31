# frozen_string_literal: true

require "nokogiri"

module Metaschema
  # Generates a W3C XML Schema (XSD 1.0) from a parsed Metaschema document.
  #
  # Usage:
  #   ms = Metaschema::Root.from_xml(File.read("metaschema.xml"))
  #   xsd = Metaschema::XsdSchemaGenerator.generate(ms)
  #   File.write("schema.xsd", xsd)
  #
  # Definitions from imported modules are resolved through DefinitionIndex,
  # so one call generates a self-contained schema for a modular metaschema
  # such as the OSCAL catalog. Inline definitions are emitted anonymously
  # in place, while top-level definitions receive stable qualified names
  # derived from the metaschema short name.
  #
  # Emitted schema:
  #
  # * root assembly elements, one per assembly declaring a root-name;
  # * a complexType per assembly with attributes for flags and a sequence
  #   matching the model declaration order (choices become xs:choice);
  # * a simpleType or complexType per field, carrying datatype
  #   restrictions and self-targeted allowed-values enumerations and
  #   matches patterns;
  # * mixed-content types for markup-line and markup-multiline;
  # * the built-in Metaschema datatypes with their pattern restrictions.
  #
  # Assembly-level identity constraints (index, is-unique, index-has-key)
  # and expect constraints are not emitted as XSD identity constraints;
  # validate those with ConstraintValidator against a generated model.
  class XsdSchemaGenerator
    XS_NS = "http://www.w3.org/2001/XMLSchema"
    METASCHEMA_NS = "http://csrc.nist.gov/ns/oscal/metaschema/1.0"
    MARKUP_TYPES = %w[markup-line markup-multiline].freeze
    SELF_TARGETS = [nil, "", ".", "value()"].freeze

    AS_TYPE_DATATYPES = {
      "string" => "StringDatatype",
      "token" => "TokenDatatype",
      "boolean" => "BooleanDatatype",
      "integer" => "IntegerDatatype",
      "positive-integer" => "PositiveIntegerDatatype",
      "negative-integer" => "NegativeIntegerDatatype",
      "non-positive-integer" => "NonPositiveIntegerDatatype",
      "non-negative-integer" => "NonNegativeIntegerDatatype",
      "decimal" => "DecimalDatatype",
      "date" => "DateDatatype",
      "date-with-timezone" => "DateWithTimezoneDatatype",
      "date-time" => "DateTimeDatatype",
      "dateTime" => "DateTimeDatatype",
      "date-time-with-timezone" => "DateTimeWithTimezoneDatatype",
      "dateTime-with-timezone" => "DateTimeWithTimezoneDatatype",
      "day-time-duration" => "DayTimeDurationDatatype",
      "year-month-duration" => "YearMonthDurationDatatype",
      "base64" => "Base64Datatype",
      "email-address" => "EmailAddressDatatype",
      "email" => "EmailAddressDatatype",
      "hostname" => "HostnameDatatype",
      "ip-v4-address" => "IPV4AddressDatatype",
      "ip-v6-address" => "IPV6AddressDatatype",
      "uri" => "URIDatatype",
      "uri-reference" => "URIReferenceDatatype",
      "uuid" => "UUIDDatatype",
    }.freeze

    DATE_PATTERN =
      "(((2000|2400|2800|(19|2[0-9](0[48]|[2468][048]|[13579][26])))-02-29)|" \
      "(((19|2[0-9])[0-9]{2})-02-(0[1-9]|1[0-9]|2[0-8]))|" \
      "(((19|2[0-9])[0-9]{2})-(0[13578]|10|12)-(0[1-9]|[12][0-9]|3[01]))|" \
      "(((19|2[0-9])[0-9]{2})-(0[469]|11)-(0[1-9]|[12][0-9]|30)))"
    TIME_PATTERN =
      "T((2[0-3]|[01][0-9]):([0-5][0-9]):([0-5][0-9])(\\.[0-9]+)?)"
    TZ_BODY =
      "(Z|(-((0[0-9]|1[0-2]):00|0[39]:30)|" \
      "\\+((0[0-9]|1[0-4]):00|(0[34569]|10):30|(0[58]|12):45)))"
    TZ_OPTIONAL = "#{TZ_BODY}?".freeze
    TZ_REQUIRED = TZ_BODY

    DATATYPE_RESTRICTIONS = {
      "Base64Datatype" => ["xs:base64Binary", "[0-9A-Za-z+/]+={0,2}"],
      "BooleanDatatype" => ["xs:boolean", "true|false|0|1"],
      "DateDatatype" => ["xs:date", DATE_PATTERN + TZ_OPTIONAL],
      "DateWithTimezoneDatatype" => ["DateDatatype",
                                     DATE_PATTERN + TZ_REQUIRED],
      "DateTimeDatatype" => ["xs:dateTime",
                             DATE_PATTERN + TIME_PATTERN + TZ_OPTIONAL],
      "DateTimeWithTimezoneDatatype" => ["DateTimeDatatype",
                                         DATE_PATTERN + TIME_PATTERN + TZ_REQUIRED],
      "DayTimeDurationDatatype" => [
        "xs:duration",
        "-?P([0-9]+D(T(([0-9]+H([0-9]+M)?(([0-9]+|[0-9]+(\\.[0-9]+)?)S)?)|" \
        "([0-9]+M(([0-9]+|[0-9]+(\\.[0-9]+)?)S)?)|([0-9]+|[0-9]+(\\.[0-9]+)?)S))?)|" \
        "T(([0-9]+H([0-9]+M)?(([0-9]+|[0-9]+(\\.[0-9]+)?)S)?)|" \
        "([0-9]+M(([0-9]+|[0-9]+(\\.[0-9]+)?)S)?)|" \
        "([0-9]+|[0-9]+(\\.[0-9]+)?)S)",
      ],
      "DecimalDatatype" => ["xs:decimal", "\\S(.*\\S)?"],
      "EmailAddressDatatype" => ["StringDatatype", "\\S.*@.*\\S"],
      "HostnameDatatype" => ["StringDatatype", nil],
      "IntegerDatatype" => ["xs:integer", "\\S(.*\\S)?"],
      "IPV4AddressDatatype" => [
        "StringDatatype",
        "((25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9][0-9]|[0-9])\\.){3}" \
        "(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9][0-9]|[0-9])",
      ],
      "IPV6AddressDatatype" => [
        "xs:string",
        "(([0-9a-fA-F]{1,4}:){7,7}[0-9a-fA-F]{1,4}|" \
        "([0-9a-fA-F]{1,4}:){1,7}:|" \
        "([0-9a-fA-F]{1,4}:){1,6}:[0-9a-fA-F]{1,4}|" \
        "([0-9a-fA-F]{1,4}:){1,5}(:[0-9a-fA-F]{1,4}){1,2}|" \
        "([0-9a-fA-F]{1,4}:){1,4}(:[0-9a-fA-F]{1,4}){1,3}|" \
        "([0-9a-fA-F]{1,4}:){1,3}(:[0-9a-fA-F]{1,4}){1,4}|" \
        "([0-9a-fA-F]{1,4}:){1,2}(:[0-9a-fA-F]{1,4}){1,5}|" \
        "[0-9a-fA-F]{1,4}:((:[0-9a-fA-F]{1,4}){1,6})|" \
        ":((:[0-9a-fA-F]{1,4}){1,7}|:)|" \
        "[fF][eE]80:(:[0-9a-fA-F]{0,4}){0,4}%[0-9a-zA-Z]{1,}|" \
        "::([fF]{4}(:0{1,4}){0,1}:){0,1}" \
        "((25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9][0-9]|[0-9]).){3,3}" \
        "(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9][0-9]|[0-9])|" \
        "([0-9a-fA-F]{1,4}:){1,4}:" \
        "((25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9][0-9]|[0-9]).){3,3}" \
        "(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9][0-9]|[0-9]))",
      ],
      "NegativeIntegerDatatype" => ["xs:negativeInteger", "\\S(.*\\S)?"],
      "NonNegativeIntegerDatatype" => ["xs:nonNegativeInteger",
                                       "\\S(.*\\S)?"],
      "NonPositiveIntegerDatatype" => ["xs:nonPositiveInteger",
                                       "\\S(.*\\S)?"],
      "PositiveIntegerDatatype" => ["xs:positiveInteger", "\\S(.*\\S)?"],
      "StringDatatype" => ["xs:string", "\\S(.*\\S)?"],
      "TokenDatatype" => ["StringDatatype",
                          "(\\p{L}|_)(\\p{L}|\\p{N}|[.\\-_])*"],
      "URIDatatype" => ["xs:anyURI", "[a-zA-Z][a-zA-Z0-9+\\-.]+:.*\\S"],
      "URIReferenceDatatype" => ["xs:anyURI", "\\S(.*\\S)?"],
      "UUIDDatatype" => [
        "StringDatatype",
        "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[45][0-9A-Fa-f]{3}-[89ABab][0-9A-Fa-f]{3}-[0-9A-Fa-f]{12}",
      ],
      "YearMonthDurationDatatype" => ["xs:duration",
                                      "-?P([0-9]+Y([0-9]+M)?)|[0-9]+M"],
    }.freeze

    def self.generate(metaschema, base_path: nil)
      new(metaschema, base_path: base_path).generate
    end

    def self.generate_from_file(metaschema_path, base_path: nil)
      base_path ||= File.dirname(File.expand_path(metaschema_path))
      generate(Root.from_xml(File.read(metaschema_path)), base_path: base_path)
    end

    def initialize(metaschema, base_path: nil)
      @index = DefinitionIndex.resolve(metaschema, base_path: base_path)
      @metaschema = metaschema
      @prefix = ncname(text_of(@metaschema.short_name) || "metaschema")
      @prefix = "metaschema-#{@prefix}" if %w[xs m].include?(@prefix)
      @target_namespace = text_of(@metaschema.namespace) || "urn:metaschema:generated"
      @value_types = {}
      @doc = Nokogiri::XML::Document.new
    end

    def generate
      root = build_schema_root
      add_annotation(root)
      emit_root_elements(root)
      @index.assemblies.each_value do |definition|
        emit_global_assembly(root, definition)
      end
      @index.fields.each_value do |definition|
        emit_global_field(root, definition)
      end
      emit_value_types(root)
      emit_datatypes(root)
      emit_markup_types(root)
      @doc.to_xml(indent: 2, save_with: Nokogiri::XML::Node::SaveOptions::AS_XML)
    end

    private

    # -- Document skeleton -------------------------------------------------------

    def build_schema_root
      schema = Nokogiri::XML::Node.new("xs:schema", @doc)
      schema["xmlns:xs"] = XS_NS
      schema["xmlns:m"] = METASCHEMA_NS
      schema["xmlns:#{@prefix}"] = @target_namespace
      schema["elementFormDefault"] = "qualified"
      schema["targetNamespace"] = @target_namespace
      version = text_of(@metaschema.schema_version)
      schema["version"] = version if present?(version)
      @doc.root = schema
      schema
    end

    def add_annotation(schema)
      annotation = add(schema, "xs:annotation")
      appinfo = add(annotation, "xs:appinfo")
      add_text(appinfo, "m:schema-name", text_of(@metaschema.schema_name))
      add_text(appinfo, "m:schema-version", text_of(@metaschema.schema_version))
      add_text(appinfo, "m:short-name", text_of(@metaschema.short_name))
      @index.root_names.each { |name| add_text(appinfo, "m:root", name) }
    end

    def emit_root_elements(schema)
      @index.root_assemblies.each do |definition|
        name = definition.root_name.content
        add(schema, "xs:element",
            "name" => name,
            "type" => qname(assembly_type_name(definition)))
      end
    end

    # -- Global definitions ------------------------------------------------------

    def emit_global_assembly(schema, definition)
      add(schema, "xs:complexType",
          "name" => assembly_type_name(definition)) do |node|
        emit_definition_annotation(node, definition)
        emit_assembly_content(node, definition, assembly_type_name(definition))
      end
    end

    def emit_global_field(schema, definition)
      type_name = field_type_name(definition)
      if markup_field?(definition)
        add(schema, "xs:complexType",
            "name" => type_name,
            "mixed" => (markup_multiline_field?(definition) ? nil : "true")) do |node|
          emit_definition_annotation(node, definition)
          emit_markup_field_content(node, definition, type_name)
        end
      elsif flag_definitions(definition).empty?
        emit_named_simple_field(schema, definition, type_name)
      else
        add(schema, "xs:complexType", "name" => type_name) do |node|
          emit_definition_annotation(node, definition)
          emit_simple_content_field(node, definition, "#{type_name}-value")
        end
      end
    end

    def emit_named_simple_field(schema, definition, type_name)
      as_type = definition.as_type || "string"
      facets = constraint_facets(definition.constraint, as_type)
      add(schema, "xs:simpleType", "name" => type_name) do |node|
        emit_definition_annotation(node, definition)
        restriction = add(node, "xs:restriction",
                          "base" => type_ref(facets[:base_type] || as_type))
        emit_facets(restriction, facets)
      end
    end

    # -- Assemblies --------------------------------------------------------------

    def emit_assembly_content(parent, definition, parent_type_name)
      flags = flag_definitions(definition)
      entries = ordered_model_entries(definition.model)
      if entries.any?
        sequence = add(parent, "xs:sequence")
        entries.each do |tag, object|
          emit_model_entry(sequence, tag, object, parent_type_name)
        end
      elsif definition.model
        add(parent, "xs:sequence")
      end
      flags.each { |flag| emit_attribute(parent, flag) }
    end

    def emit_inline_assembly(parent, definition, element_name, min_occurs,
max_occurs)
      element = add(parent, "xs:element",
                    occurrence_attributes(element_name, min_occurs, max_occurs))
      add(element, "xs:complexType") do |node|
        emit_definition_annotation(node, definition)
        emit_assembly_content(node, definition, element_name)
      end
    end

    def ordered_model_entries(model)
      return [] unless model

      queues = {
        "field" => Array(model.field).dup,
        "define-field" => Array(model.define_field).dup,
        "assembly" => Array(model.assembly).dup,
        "define-assembly" => Array(model.define_assembly).dup,
        "choice" => Array(model.choice).dup,
        "choice-group" => Array(model.choice_group).dup,
      }
      entries = model_element_order(model).filter_map do |tag|
        list = queues[tag]
        next unless list && !list.empty?

        [tag, list.shift]
      end
      queues.each do |tag, list|
        list.each { |object| entries << [tag, object] }
      end
      entries << ["any", model.any] if model.any
      entries
    end

    def model_element_order(model)
      return [] unless model.is_a?(Lutaml::Model::Serializable)

      order = model.element_order
      return [] unless order

      order.filter_map do |item|
        item.element_tag if item.is_a?(Lutaml::Xml::Element) && item.element?
      end
    end

    def emit_model_entry(parent, tag, object, parent_type_name)
      case tag
      when "field" then emit_field_reference(parent, object)
      when "define-field"
        emit_inline_field(parent, object, parent_type_name)
      when "assembly" then emit_assembly_reference(parent, object)
      when "define-assembly"
        emit_inline_assembly(parent, object, object.name,
                             object.min_occurs, object.max_occurs)
      when "choice" then emit_choice(parent, object, parent_type_name)
      when "choice-group"
        emit_choice_group(parent, object, parent_type_name)
      when "any"
        add(parent, "xs:any",
            "processContents" => "lax",
            "minOccurs" => "0",
            "maxOccurs" => "unbounded")
      end
    end

    def emit_field_reference(parent, reference)
      definition = @index.field(reference.ref)
      return unless definition

      effective_name = use_name(reference) || use_name(definition) || reference.ref
      if reference.in_xml == "UNWRAPPED" && markup_field?(definition)
        add_unwrapped_markup(parent, definition, reference.min_occurs,
                             reference.max_occurs)
      elsif reference.group_as&.in_xml == "GROUPED"
        wrapper = add(parent, "xs:element",
                      occurrence_attributes(reference.group_as.name,
                                            reference.min_occurs,
                                            reference.max_occurs))
        add(wrapper, "xs:complexType") do |complex_type|
          sequence = add(complex_type, "xs:sequence")
          add(sequence, "xs:element",
              "name" => effective_name,
              "type" => qname(field_type_name(definition)),
              "minOccurs" => "1",
              "maxOccurs" => "1")
        end
      else
        add(parent, "xs:element",
            occurrence_attributes(effective_name, reference.min_occurs,
                                  reference.max_occurs).merge(
                                    "type" => qname(field_type_name(definition)),
                                  ))
      end
    end

    def emit_inline_field(parent, definition, parent_type_name)
      return unless definition.name

      element_name = definition.name
      if definition.in_xml == "UNWRAPPED" && markup_field?(definition)
        add_unwrapped_markup(parent, definition, definition.min_occurs,
                             definition.max_occurs)
      elsif definition.group_as&.in_xml == "GROUPED"
        wrapper = add(parent, "xs:element",
                      occurrence_attributes(definition.group_as.name,
                                            definition.min_occurs,
                                            definition.max_occurs))
        add(wrapper, "xs:complexType") do |complex_type|
          sequence = add(complex_type, "xs:sequence")
          inner = add(sequence, "xs:element",
                      "name" => element_name,
                      "minOccurs" => "1",
                      "maxOccurs" => "1")
          emit_field_type(inner, definition, parent_type_name, element_name)
        end
      else
        element = add(parent, "xs:element",
                      occurrence_attributes(element_name, definition.min_occurs,
                                            definition.max_occurs))
        emit_field_type(element, definition, parent_type_name, element_name)
      end
    end

    def add_unwrapped_markup(parent, definition, min_occurs, max_occurs)
      group_name = if markup_multiline_field?(definition)
                     "blockElementGroup"
                   else
                     "inlineMarkupGroup"
                   end
      min = min_occurs_value(min_occurs).positive? ? 1 : 0
      max = if markup_multiline_field?(definition)
              "unbounded"
            else
              max_occurs_value(max_occurs)
            end
      add(parent, "xs:group",
          "ref" => qname(group_name),
          "minOccurs" => min.to_s,
          "maxOccurs" => max)
    end

    def emit_field_type(element, definition, parent_type_name, element_name)
      if markup_field?(definition)
        emit_inline_markup_field(element, definition, element_name)
      elsif flag_definitions(definition).empty?
        as_type = definition.as_type || "string"
        facets = constraint_facets(definition.constraint, as_type)
        add(element, "xs:simpleType") do |node|
          restriction = add(node, "xs:restriction",
                            "base" => type_ref(facets[:base_type] || as_type))
          emit_facets(restriction, facets)
        end
      else
        helper = "#{ncname(parent_type_name)}-#{ncname(element_name)}-value"
        add(element, "xs:complexType") do |node|
          emit_simple_content_field(node, definition, helper)
        end
      end
    end

    def emit_assembly_reference(parent, reference)
      definition = @index.assembly(reference.ref)
      return unless definition

      effective_name = use_name(reference) || use_name(definition) || reference.ref
      if reference.group_as&.in_xml == "GROUPED"
        wrapper = add(parent, "xs:element",
                      occurrence_attributes(reference.group_as.name,
                                            reference.min_occurs,
                                            reference.max_occurs))
        add(wrapper, "xs:complexType") do |complex_type|
          sequence = add(complex_type, "xs:sequence")
          add(sequence, "xs:element",
              "name" => effective_name,
              "type" => qname(assembly_type_name(definition)),
              "minOccurs" => "1",
              "maxOccurs" => "1")
        end
      else
        add(parent, "xs:element",
            occurrence_attributes(effective_name, reference.min_occurs,
                                  reference.max_occurs).merge(
                                    "type" => qname(assembly_type_name(definition)),
                                  ))
      end
    end

    # -- Choices -----------------------------------------------------------------

    def emit_choice(parent, choice, parent_type_name)
      add(parent, "xs:choice") do |node|
        emit_choice_members(node, choice, parent_type_name)
      end
    end

    def emit_choice_group(parent, choice, parent_type_name)
      group_as = choice.group_as
      if group_as && group_as.in_xml == "GROUPED"
        wrapper = add(parent, "xs:element",
                      occurrence_attributes(group_as.name, choice.min_occurs,
                                            choice.max_occurs))
        add(wrapper, "xs:complexType") do |complex_type|
          add(complex_type, "xs:choice") do |node|
            emit_choice_members(node, choice, parent_type_name)
          end
        end
      else
        add(parent, "xs:choice",
            occurrence_attributes(nil, choice.min_occurs,
                                  choice.max_occurs)) do |node|
          emit_choice_members(node, choice, parent_type_name)
        end
      end
    end

    def emit_choice_members(parent, choice, parent_type_name)
      Array(choice.field).each { |ref| emit_field_reference(parent, ref) }
      Array(choice.assembly).each { |ref| emit_assembly_reference(parent, ref) }
      Array(choice.define_field).each do |definition|
        emit_choice_inline_field(parent, definition, parent_type_name)
      end
      Array(choice.define_assembly).each do |definition|
        emit_inline_assembly(parent, definition, definition.name,
                             definition.min_occurs, definition.max_occurs)
      end
    end

    def emit_choice_inline_field(parent, definition, parent_type_name)
      return unless definition.name

      element = add(parent, "xs:element",
                    occurrence_attributes(definition.name,
                                          definition.min_occurs,
                                          definition.max_occurs))
      emit_field_type(element, definition, parent_type_name, definition.name)
    end

    # -- Field bodies ------------------------------------------------------------

    def emit_simple_content_field(parent, definition, helper_type_name)
      as_type = definition.as_type || "string"
      facets = constraint_facets(definition.constraint, as_type)
      base = if facets_present?(facets)
               register_value_type(helper_type_name, facets[:base_type] || as_type,
                                   facets)
             else
               type_ref(facets[:base_type] || as_type)
             end
      add(parent, "xs:simpleContent") do |simple_content|
        extension = add(simple_content, "xs:extension", "base" => base)
        flag_definitions(definition).each do |flag|
          emit_attribute(extension, flag)
        end
      end
    end

    def emit_markup_field_content(parent, definition, _type_name)
      base = markup_base_type(definition)
      flag_defs = flag_definitions(definition)
      if flag_defs.empty?
        add(parent, "xs:complexContent") do |complex_content|
          add(complex_content, "xs:extension", "base" => qname(base))
        end
      else
        add(parent, "xs:complexContent") do |complex_content|
          extension = add(complex_content, "xs:extension",
                          "base" => qname(base))
          flag_defs.each { |flag| emit_attribute(extension, flag) }
        end
      end
    end

    def emit_inline_markup_field(element, definition, _element_name)
      flag_defs = flag_definitions(definition)
      mixed = markup_multiline_field?(definition) ? nil : "true"
      base = markup_base_type(definition)
      add(element, "xs:complexType", "mixed" => mixed) do |complex_type|
        emit_definition_annotation(complex_type, definition)
        add(complex_type, "xs:complexContent") do |complex_content|
          extension = add(complex_content, "xs:extension",
                          "base" => qname(base))
          flag_defs.each { |flag| emit_attribute(extension, flag) }
        end
      end
    end

    def register_value_type(name, base_type, facets)
      @value_types[name] = { base_type: base_type, facets: facets }
      qname(name)
    end

    def emit_value_types(schema)
      @value_types.each do |name, data|
        add(schema, "xs:simpleType", "name" => name) do |node|
          restriction = add(node, "xs:restriction",
                            "base" => type_ref(data[:base_type]))
          emit_facets(restriction, data[:facets])
        end
      end
    end

    # -- Flags -------------------------------------------------------------------

    def flag_definitions(definition)
      flags = Array(definition.define_flag).map do |flag|
        { name: flag.name, as_type: flag.as_type || "string",
          required: flag.required, default: flag.default,
          constraint: flag.constraint }
      end
      Array(definition.flag).each do |reference|
        resolved = @index.flag(reference.ref)
        name = use_name(reference) || reference.ref
        if resolved
          flags << { name: name, as_type: resolved.as_type || "string",
                     required: reference.required || resolved.required,
                     default: reference.default || resolved.default,
                     constraint: resolved.constraint }
        else
          flags << { name: name, as_type: "string",
                     required: reference.required, default: reference.default }
        end
      end
      flags.reject { |flag| flag[:name].nil? || flag[:name].empty? }
    end

    def emit_attribute(parent, flag)
      as_type = flag[:as_type] || "string"
      facets = constraint_facets(flag[:constraint], as_type)
      attrs = { "name" => flag[:name] }
      required = flag[:required].to_s == "yes"
      attrs["use"] = "required" if required
      attrs["default"] = flag[:default] if !required && present?(flag[:default])
      if facets_present?(facets)
        attribute = add(parent, "xs:attribute", attrs)
        add(attribute, "xs:simpleType") do |node|
          restriction = add(node, "xs:restriction",
                            "base" => type_ref(facets[:base_type] || as_type))
          emit_facets(restriction, facets)
        end
      else
        attrs["type"] = type_ref(as_type)
        add(parent, "xs:attribute", attrs)
      end
    end

    # -- Constraints -------------------------------------------------------------

    def constraint_facets(constraint, _as_type)
      facets = { enum: [], pattern: nil, base_type: nil }
      return facets unless constraint

      allowed = Array(constraint.allowed_values).find do |item|
        self_targeted?(allowed_target(item)) &&
          item.allow_other != "yes" &&
          Array(item.enum).any?
      end
      if allowed
        facets[:enum] = Array(allowed.enum).filter_map(&:value)
      end

      Array(constraint.matches).each do |match|
        next unless self_targeted?(match_target(match))

        facets[:base_type] ||= match.datatype if match.datatype &&
          AS_TYPE_DATATYPES.key?(match.datatype)
        pattern = xsd_pattern(match.regex)
        facets[:pattern] ||= pattern if pattern
      end
      facets
    end

    def allowed_target(item)
      item.is_a?(TargetedAllowedValuesConstraintType) ? item.target : nil
    end

    def match_target(item)
      item.is_a?(TargetedMatchesConstraintType) ? item.target : nil
    end

    def self_targeted?(target)
      SELF_TARGETS.include?(target)
    end

    def emit_facets(restriction, facets)
      facets[:enum].each do |value|
        add(restriction, "xs:enumeration", "value" => value)
      end
      if facets[:pattern]
        add(restriction, "xs:pattern",
            "value" => facets[:pattern])
      end
    end

    def facets_present?(facets)
      facets[:enum].any? || !facets[:pattern].nil? ||
        !facets[:base_type].nil?
    end

    def xsd_pattern(regex)
      return nil unless present?(regex)
      return nil if regex.include?("(?")
      return nil if regex.include?("\\b")

      pattern = regex
      anchored_start = pattern.start_with?("^")
      anchored_end = pattern.end_with?("$")
      pattern = pattern[1..] if anchored_start
      pattern = pattern[0..-2] if anchored_end
      pattern = "#{pattern}.*" if anchored_start && !anchored_end
      pattern = ".*#{pattern}" if anchored_end && !anchored_start
      pattern
    end

    # -- Datatypes and markup ----------------------------------------------------

    def emit_datatypes(schema)
      DATATYPE_RESTRICTIONS.each do |name, (base, pattern)|
        add(schema, "xs:simpleType", "name" => name) do |node|
          restriction = add(node, "xs:restriction",
                            "base" => datatype_base(base))
          add(restriction, "xs:pattern", "value" => pattern) if pattern
        end
      end
      AS_TYPE_DATATYPES.each do |as_type, datatype|
        add(schema, "xs:simpleType", "name" => as_type) do |node|
          add(node, "xs:restriction", "base" => qname(datatype))
        end
      end
    end

    def datatype_base(base)
      if base.start_with?("xs:")
        base
      elsif DATATYPE_RESTRICTIONS.key?(base)
        qname(base)
      else
        "xs:string"
      end
    end

    def emit_markup_types(schema)
      emit_inline_markup_types(schema)
      emit_multiline_markup_types(schema)
    end

    def emit_inline_markup_types(schema)
      add(schema, "xs:complexType", "name" => "MarkupLineDatatype",
                                    "mixed" => "true") do |node|
        add(node, "xs:complexContent") do |complex_content|
          add(complex_content, "xs:extension",
              "base" => qname("inlineMarkupType"))
        end
      end
      add(schema, "xs:complexType", "name" => "inlineMarkupType",
                                    "mixed" => "true") do |node|
        add(node, "xs:choice", "minOccurs" => "0",
                               "maxOccurs" => "unbounded") do |choice|
          add(choice, "xs:element", "name" => "a",
                                    "type" => qname("anchorType"))
          add(choice, "xs:element", "name" => "insert",
                                    "type" => qname("insertType"))
          add(choice, "xs:element", "name" => "br")
          add(choice, "xs:group", "ref" => qname("phraseMarkupGroup"))
        end
      end
      add(schema, "xs:group", "name" => "phraseMarkupGroup") do |group|
        add(group, "xs:choice") do |choice|
          add(choice, "xs:element", "name" => "code",
                                    "type" => qname("codeType"))
          %w[em i b strong sub sup q].each do |name|
            add(choice, "xs:element", "name" => name,
                                      "type" => qname("inlineMarkupType"))
          end
          add(choice, "xs:element", "name" => "img",
                                    "type" => qname("imageType"))
        end
      end
      add(schema, "xs:complexType", "name" => "anchorType",
                                    "mixed" => "true") do |node|
        add(node, "xs:choice", "minOccurs" => "0",
                               "maxOccurs" => "unbounded") do |choice|
          add(choice, "xs:group", "ref" => qname("phraseMarkupGroup"))
        end
        add(node, "xs:attribute", "name" => "href", "type" => "xs:anyURI")
        add(node, "xs:attribute", "name" => "title", "type" => "xs:string")
      end
      add(schema, "xs:complexType", "name" => "codeType") do |node|
        add(node, "xs:complexContent") do |complex_content|
          extension = add(complex_content, "xs:extension",
                          "base" => qname("inlineMarkupType"))
          add(extension, "xs:attribute", "name" => "class",
                                         "type" => "xs:token")
        end
      end
      add(schema, "xs:complexType", "name" => "imageType") do |node|
        add(node, "xs:attribute", "name" => "alt", "type" => "xs:string")
        add(node, "xs:attribute", "name" => "src", "use" => "required",
                                  "type" => "xs:anyURI")
        add(node, "xs:attribute", "name" => "title", "type" => "xs:string")
      end
      add(schema, "xs:complexType", "name" => "insertType") do |node|
        add(node, "xs:attribute", "name" => "type", "use" => "required",
                                  "type" => "xs:NCName")
        add(node, "xs:attribute", "name" => "id-ref", "use" => "required",
                                  "type" => "xs:NCName")
      end
    end

    def emit_multiline_markup_types(schema)
      add(schema, "xs:complexType",
          "name" => "MarkupMultilineDatatype") do |node|
        add(node, "xs:choice", "minOccurs" => "1",
                               "maxOccurs" => "unbounded") do |choice|
          add(choice, "xs:group", "ref" => qname("blockElementGroup"))
        end
      end
      add(schema, "xs:group", "name" => "blockElementGroup") do |group|
        add(group, "xs:choice") do |choice|
          add(choice, "xs:group", "ref" => qname("headingBlockElementGroup"))
          add(choice, "xs:group", "ref" => qname("listsGroup"))
          add(choice, "xs:group", "ref" => qname("blockTextGroup"))
          add(choice, "xs:element", "name" => "p",
                                    "type" => qname("inlineMarkupType"))
          add(choice, "xs:element", "name" => "table",
                                    "type" => qname("tableType"))
          add(choice, "xs:element", "name" => "img",
                                    "type" => qname("imageType"))
        end
      end
      add(schema, "xs:group", "name" => "headingBlockElementGroup") do |group|
        add(group, "xs:choice") do |choice|
          (1..6).each do |level|
            add(choice, "xs:element", "name" => "h#{level}",
                                      "type" => qname("inlineMarkupType"))
          end
        end
      end
      add(schema, "xs:group", "name" => "blockTextGroup") do |group|
        add(group, "xs:choice") do |choice|
          add(choice, "xs:element", "name" => "pre",
                                    "type" => qname("preformattedType"))
          add(choice, "xs:element", "name" => "hr")
          add(choice, "xs:element", "name" => "blockquote",
                                    "type" => qname("blockQuoteType"))
        end
      end
      add(schema, "xs:group", "name" => "listsGroup") do |group|
        add(group, "xs:choice") do |choice|
          add(choice, "xs:element", "name" => "ul", "type" => qname("listType"))
          add(choice, "xs:element", "name" => "ol",
                                    "type" => qname("orderedListType"))
        end
      end
      add(schema, "xs:complexType", "name" => "preformattedType",
                                    "mixed" => "true") do |node|
        add(node, "xs:complexContent") do |complex_content|
          add(complex_content, "xs:extension",
              "base" => qname("inlineMarkupType"))
        end
      end
      add(schema, "xs:complexType", "name" => "listType") do |node|
        add(node, "xs:sequence") do |sequence|
          add(sequence, "xs:element", "name" => "li",
                                      "type" => qname("listItemType"),
                                      "minOccurs" => "1", "maxOccurs" => "unbounded")
        end
      end
      add(schema, "xs:complexType", "name" => "orderedListType") do |node|
        add(node, "xs:complexContent") do |complex_content|
          extension = add(complex_content, "xs:extension",
                          "base" => qname("listType"))
          add(extension, "xs:attribute", "name" => "start",
                                         "type" => "xs:nonNegativeInteger")
        end
      end
      add(schema, "xs:complexType", "name" => "listItemType",
                                    "mixed" => "true") do |node|
        add(node, "xs:choice", "minOccurs" => "0",
                               "maxOccurs" => "unbounded") do |choice|
          add(choice, "xs:group", "ref" => qname("inlineMarkupGroup"))
          add(choice, "xs:group", "ref" => qname("listsGroup"))
          add(choice, "xs:group", "ref" => qname("blockTextGroup"))
          add(choice, "xs:group", "ref" => qname("headingBlockElementGroup"))
          add(choice, "xs:element", "name" => "p",
                                    "type" => qname("inlineMarkupType"))
        end
      end
      add(schema, "xs:group", "name" => "inlineMarkupGroup") do |group|
        add(group, "xs:choice") do |choice|
          add(choice, "xs:element", "name" => "a",
                                    "type" => qname("anchorType"))
          add(choice, "xs:element", "name" => "insert",
                                    "type" => qname("insertType"))
          add(choice, "xs:element", "name" => "br")
          add(choice, "xs:group", "ref" => qname("phraseMarkupGroup"))
        end
      end
      add(schema, "xs:complexType", "name" => "tableType") do |node|
        add(node, "xs:sequence") do |sequence|
          add(sequence, "xs:element", "name" => "tr",
                                      "type" => qname("tableRowType"),
                                      "minOccurs" => "1", "maxOccurs" => "unbounded")
        end
      end
      add(schema, "xs:complexType", "name" => "tableRowType") do |node|
        add(node, "xs:choice", "minOccurs" => "1",
                               "maxOccurs" => "unbounded") do |choice|
          add(choice, "xs:element", "name" => "td",
                                    "type" => qname("tableCellType"),
                                    "minOccurs" => "1", "maxOccurs" => "unbounded")
          add(choice, "xs:element", "name" => "th",
                                    "type" => qname("tableCellType"),
                                    "minOccurs" => "1", "maxOccurs" => "unbounded")
        end
      end
      add(schema, "xs:complexType", "name" => "tableCellType",
                                    "mixed" => "true") do |node|
        add(node, "xs:complexContent") do |complex_content|
          extension = add(complex_content, "xs:extension",
                          "base" => qname("inlineMarkupType"))
          add(extension, "xs:attribute", "name" => "align",
                                         "type" => qname("alignType"), "default" => "left")
        end
      end
      add(schema, "xs:simpleType", "name" => "alignType") do |node|
        restriction = add(node, "xs:restriction", "base" => "xs:token")
        %w[left center right].each do |value|
          add(restriction, "xs:enumeration", "value" => value)
        end
      end
      add(schema, "xs:complexType", "name" => "blockQuoteType") do |node|
        add(node, "xs:choice", "minOccurs" => "0",
                               "maxOccurs" => "unbounded") do |choice|
          add(choice, "xs:group", "ref" => qname("blockElementGroup"))
        end
      end
    end

    # -- Names and values --------------------------------------------------------

    def assembly_type_name(definition)
      "#{@prefix}-#{ncname(definition.name)}-ASSEMBLY"
    end

    def field_type_name(definition)
      "#{@prefix}-#{ncname(definition.name)}-FIELD"
    end

    def type_ref(as_type)
      name = as_type.to_s
      name = "string" unless AS_TYPE_DATATYPES.key?(name)
      qname(name)
    end

    def qname(local_name)
      "#{@prefix}:#{local_name}"
    end

    def ncname(value)
      name = value.to_s.gsub(/[^A-Za-z0-9_.-]/, "-")
      name = "n-#{name}" if name.empty? || name.match?(/\A[.\-0-9]/)
      name
    end

    def use_name(object)
      object.use_name&.content
    end

    def occurrence_attributes(name, min_occurs, max_occurs)
      attrs = {}
      attrs["name"] = name if name
      attrs["minOccurs"] = min_occurs_value(min_occurs).to_s
      attrs["maxOccurs"] = max_occurs_value(max_occurs).to_s
      attrs
    end

    def min_occurs_value(value)
      return 0 if value.nil?

      value.to_i
    end

    def max_occurs_value(value)
      return "1" if value.nil?

      value.to_s
    end

    def markup_field?(definition)
      MARKUP_TYPES.include?(definition.as_type.to_s)
    end

    def markup_multiline_field?(definition)
      definition.as_type.to_s == "markup-multiline"
    end

    def markup_base_type(definition)
      markup_multiline_field?(definition) ? "MarkupMultilineDatatype" : "MarkupLineDatatype"
    end

    def present?(value)
      !value.nil? && !value.to_s.empty?
    end

    def emit_definition_annotation(parent, definition)
      formal_name = text_of(definition.formal_name)
      description = text_of(definition.description)
      return unless present?(formal_name) || present?(description)

      annotation = add(parent, "xs:annotation")
      appinfo = add(annotation, "xs:appinfo")
      add_text(appinfo, "m:formal-name", formal_name) if present?(formal_name)
      add_text(appinfo, "m:description", description) if present?(description)
    end

    def text_of(value)
      case value
      when nil then nil
      when String then value
      when Array then value.filter_map { |item| text_of(item) }.join
      when Lutaml::Model::Serializable
        content = value.class.attributes.key?(:content) ? value.content : nil
        content.is_a?(Array) ? content.join : content.to_s
      else
        value.to_s
      end
    end

    # -- Nokogiri node helpers ---------------------------------------------------

    def add(parent, name, attrs = {})
      node = Nokogiri::XML::Node.new(name, @doc)
      attrs.each do |key, value|
        node[key.to_s] = value.to_s unless value.nil?
      end
      parent.add_child(node)
      yield(node) if block_given?
      node
    end

    def add_text(parent, name, value)
      node = add(parent, name)
      node.content = value
      node
    end
  end
end
