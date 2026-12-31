# frozen_string_literal: true

require "json"

module Metaschema
  # Generates JSON Schema (draft-07) from a parsed Metaschema document.
  #
  # Usage:
  #   ms = Metaschema::Root.from_xml(File.read("metaschema.xml"))
  #   schema = Metaschema::JsonSchemaGenerator.generate(ms)
  #   puts JSON.pretty_generate(schema)
  #
  # Definitions from imported modules are resolved through DefinitionIndex,
  # so a modular metaschema (for example the OSCAL catalog, which imports
  # metadata and control-common) produces one closed schema. Each root
  # assembly contributes a top-level property; inline definitions are
  # embedded in place, avoiding name collisions between local definitions
  # that share a name across assemblies.
  #
  # Supported JSON Schema facets: type, enum (self-targeted allowed-values,
  # honoring allow-other), pattern (matches regex and datatype patterns),
  # format (uri, uri-reference, date, date-time), required, additionalProperties,
  # array cardinality for ARRAY and SINGLETON_OR_ARRAY groups, and BY_KEY
  # dynamic properties.
  #
  # Constraints that express cross-instance or Metapath rules (expect,
  # index, is-unique, index-has-key, has-cardinality) have no draft-07
  # equivalent and are validated by ConstraintValidator on a generated
  # model instead.
  class JsonSchemaGenerator
    SCHEMA_URI = "http://json-schema.org/draft-07/schema#"

    DATE_PATTERN =
      "(((2000|2400|2800|(19|2[0-9](0[48]|[2468][048]|[13579][26])))-02-29)|" \
      "(((19|2[0-9])[0-9]{2})-02-(0[1-9]|1[0-9]|2[0-8]))|" \
      "(((19|2[0-9])[0-9]{2})-(0[13578]|10|12)-(0[1-9]|[12][0-9]|3[01]))|" \
      "(((19|2[0-9])[0-9]{2})-(0[469]|11)-(0[1-9]|[12][0-9]|30)))"
    TIME_PATTERN =
      "T(2[0-3]|[01][0-9]):([0-5][0-9]):([0-5][0-9])(\\.[0-9]+)?"
    TZ_OPTIONAL =
      "(Z|(-((0[0-9]|1[0-2]):00|0[39]:30)|" \
      "\\+((0[0-9]|1[0-4]):00|(0[34569]|10):30|(0[58]|12):45)))"
    TZ_REQUIRED =
      "(Z|(-((0[0-9]|1[0-2]):00|0[39]:30)|" \
      "\\+((0[0-9]|1[0-4]):00|(0[34569]|10):30|(0[58]|12):45)))"

    TYPE_MAP = {
      "string" => {
        "type" => "string",
        "pattern" => "^\\S(.*\\S)?$",
      },
      "token" => {
        "type" => "string",
        "pattern" => "^(\\p{L}|_)(\\p{L}|\\p{N}|[.\\-_])*$",
      },
      "boolean" => { "type" => "boolean" },
      "integer" => { "type" => "integer" },
      "negative-integer" => { "type" => "integer", "maximum" => -1 },
      "non-positive-integer" => { "type" => "integer", "maximum" => 0 },
      "positive-integer" => { "type" => "integer", "minimum" => 1 },
      "non-negative-integer" => { "type" => "integer", "minimum" => 0 },
      "decimal" => { "type" => "number" },
      "date" => {
        "type" => "string",
        "pattern" => "^#{DATE_PATTERN}#{TZ_OPTIONAL}?$",
      },
      "date-with-timezone" => {
        "type" => "string",
        "pattern" => "^#{DATE_PATTERN}#{TZ_REQUIRED}$",
      },
      "date-time" => {
        "type" => "string",
        "pattern" => "^#{DATE_PATTERN}#{TIME_PATTERN}#{TZ_OPTIONAL}?$",
      },
      "dateTime" => {
        "type" => "string",
        "pattern" => "^#{DATE_PATTERN}#{TIME_PATTERN}#{TZ_OPTIONAL}?$",
      },
      "date-time-with-timezone" => {
        "type" => "string",
        "format" => "date-time",
        "pattern" => "^#{DATE_PATTERN}#{TIME_PATTERN}#{TZ_REQUIRED}$",
      },
      "dateTime-with-timezone" => {
        "type" => "string",
        "format" => "date-time",
        "pattern" => "^#{DATE_PATTERN}#{TIME_PATTERN}#{TZ_REQUIRED}$",
      },
      "day-time-duration" => {
        "type" => "string",
        "pattern" => "^-?P([0-9]+D(T(([0-9]+H([0-9]+M)?(([0-9]+|[0-9]+(\\.[0-9]+)?)S)?)|" \
                     "([0-9]+M(([0-9]+|[0-9]+(\\.[0-9]+)?)S)?)|" \
                     "([0-9]+|[0-9]+(\\.[0-9]+)?)S))?)|" \
                     "T(([0-9]+H([0-9]+M)?(([0-9]+|[0-9]+(\\.[0-9]+)?)S)?)|" \
                     "([0-9]+M(([0-9]+|[0-9]+(\\.[0-9]+)?)S)?)|" \
                     "([0-9]+|[0-9]+(\\.[0-9]+)?)S)$",
      },
      "year-month-duration" => {
        "type" => "string",
        "pattern" => "^-?P([0-9]+Y([0-9]+M)?)|[0-9]+M$",
      },
      "base64" => {
        "type" => "string",
        "pattern" => "^[0-9A-Za-z+/]+={0,2}$",
        "contentEncoding" => "base64",
      },
      "email-address" => {
        "type" => "string",
        "format" => "email",
        "pattern" => "^.+@.+$",
      },
      "email" => {
        "type" => "string",
        "format" => "email",
        "pattern" => "^.+@.+$",
      },
      "hostname" => { "type" => "string" },
      "ip-v4-address" => {
        "type" => "string",
        "format" => "ipv4",
        "pattern" => "^((25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9][0-9]|[0-9])\\.){3}" \
                     "(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9][0-9]|[0-9])$",
      },
      "ip-v6-address" => {
        "type" => "string",
        "format" => "ipv6",
      },
      "uri" => {
        "type" => "string",
        "format" => "uri",
        "pattern" => "^[a-zA-Z][a-zA-Z0-9+\\-.]+:.+$",
      },
      "uri-reference" => {
        "type" => "string",
        "format" => "uri-reference",
      },
      "uuid" => {
        "type" => "string",
        "pattern" => "^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[45][0-9A-Fa-f]{3}-" \
                     "[89ABab][0-9A-Fa-f]{3}-[0-9A-Fa-f]{12}$",
      },
      "markup-line" => { "type" => "string", "pattern" => "^[^\n]+$" },
      "markup-multiline" => { "type" => "string" },
    }.freeze

    SELF_TARGETS = [nil, "", ".", "value()"].freeze

    def self.generate(metaschema, id: nil, base_path: nil)
      new(metaschema, id: id, base_path: base_path).generate
    end

    def self.generate_from_file(metaschema_path, id: nil, base_path: nil)
      base_path ||= File.dirname(File.expand_path(metaschema_path))
      generate(Root.from_xml(File.read(metaschema_path)), id: id,
                                                          base_path: base_path)
    end

    def initialize(metaschema, id: nil, base_path: nil)
      @metaschema = metaschema
      @id = id
      @index = DefinitionIndex.resolve(metaschema, base_path: base_path)
      @definitions = {}
      @building = {}
    end

    def generate
      @index.assemblies.each_value { |definition| build_assembly_schema(definition) }
      @index.fields.each_value { |definition| build_field_def_schema(definition) }

      root_assemblies = @index.root_assemblies
      schema = {
        "$schema" => SCHEMA_URI,
        "$id" => @id,
        "type" => "object",
      }.compact
      apply_roots(schema, root_assemblies)
      schema["additionalProperties"] = false if root_assemblies.any?
      schema["definitions"] = @definitions
      schema
    end

    private

    def apply_roots(schema, root_assemblies)
      return if root_assemblies.empty?

      root_names = root_assemblies.map { |definition| definition.root_name.content }
      properties = { "$schema" => { "type" => "string" } }
      root_assemblies.each do |definition|
        root_name = definition.root_name.content
        properties[root_name] = { "$ref" => "#/definitions/#{definition.name}" }
      end
      schema["properties"] = properties
      if root_assemblies.one?
        schema["required"] = [root_names.first]
      else
        schema["oneOf"] = root_names.map do |name|
          { "required" => [name] }
        end
      end
    end

    # ── Assemblies ─────────────────────────────────────────────────────

    def build_assembly_schema(definition)
      name = definition.name
      return @definitions[name] if @definitions.key?(name)

      assembly = { "type" => "object" }
      @definitions[name] = assembly
      @building[name] = true
      populate_assembly_schema(assembly, definition)
      @building.delete(name)
      assembly
    end

    def populate_assembly_schema(schema, definition, exclude_flags: [])
      props = {}
      required = []
      flags = flag_definitions(definition, exclude_flags: exclude_flags)
      flags.each do |flag|
        props[flag[:name]] = flag_schema(flag)
        required << flag[:name] if flag[:required].to_s == "yes"
      end
      model = definition.model
      choice_requirements = []
      if model
        model_entries(model).each do |tag, object|
          if tag == "choice"
            names = add_choice(props, required, object, definition.name)
            choice_requirements << names unless names.empty?
          elsif tag == "choice-group"
            names = add_choice_group(props, required, object, definition.name)
            choice_requirements << names unless names.empty?
          else
            add_model_entry(props, required, tag, object, definition.name)
          end
        end
      end
      apply_definition_metadata(schema, definition)
      schema["properties"] = props
      schema["required"] = required unless required.empty?
      unless choice_requirements.empty?
        schema["allOf"] = choice_requirements.map do |names|
          { "anyOf" => names.map { |name| { "required" => [name] } } }
        end
      end
      schema["additionalProperties"] = false
    end

    def build_inline_assembly_schema(definition, _parent_name)
      schema = { "type" => "object" }
      populate_assembly_schema(schema, definition)
      schema
    end

    def model_entries(model)
      entries = []
      add_model_entries(entries, "field", model.field)
      add_model_entries(entries, "define-field", model.define_field)
      add_model_entries(entries, "assembly", model.assembly)
      add_model_entries(entries, "define-assembly", model.define_assembly)
      add_model_entries(entries, "choice", model.choice)
      add_model_entries(entries, "choice-group", model.choice_group)
      entries
    end

    def add_model_entries(entries, tag, list)
      Array(list).each { |object| entries << [tag, object] }
    end

    def add_model_entry(props, required, tag, object, parent_name)
      case tag
      when "field"
        add_field_reference(props, required, object)
      when "define-field"
        add_inline_field(props, required, object, parent_name)
      when "assembly"
        add_assembly_reference(props, required, object)
      when "define-assembly"
        add_inline_assembly(props, required, object, parent_name)
      when "choice"
        add_choice(props, required, object, parent_name)
      when "choice-group"
        add_choice_group(props, required, object, parent_name)
      end
    end

    def add_choice(props, required, choice, parent_name)
      before = required.length
      Array(choice.field).each { |ref| add_field_reference(props, required, ref) }
      Array(choice.assembly).each do |ref|
        add_assembly_reference(props, required, ref)
      end
      Array(choice.define_field).each do |definition|
        add_inline_field(props, required, definition, parent_name)
      end
      Array(choice.define_assembly).each do |definition|
        add_inline_assembly(props, required, definition, parent_name)
      end
      required.slice!(before..) || []
    end

    def add_choice_group(props, required, choice, parent_name)
      add_choice(props, required, choice, parent_name)
    end

    # ── References ─────────────────────────────────────────────────────

    def add_field_reference(props, required, reference)
      definition = @index.field(reference.ref)
      return unless definition

      name = reference_name(reference, definition, reference.group_as)
      schema = grouped_field_schema(
        definition, reference.group_as,
        min_occurs: min_occurs(reference), max_occurs: max_occurs(reference)
      )
      props[name] = schema
      required << name if min_occurs(reference).positive?
    end

    def add_assembly_reference(props, required, reference)
      definition = @index.assembly(reference.ref)
      return unless definition

      name = reference_name(reference, definition, reference.group_as)
      props[name] = grouped_assembly_schema(
        definition, reference.group_as,
        min_occurs: min_occurs(reference), max_occurs: max_occurs(reference)
      )
      required << name if min_occurs(reference).positive?
    end

    def add_inline_field(props, required, definition, _parent_name)
      return unless definition.name

      name = definition.group_as&.name || definition.name
      props[name] = grouped_field_schema(
        definition, definition.group_as,
        min_occurs: min_occurs(definition), max_occurs: max_occurs(definition)
      )
      required << name if min_occurs(definition).positive?
    end

    def add_inline_assembly(props, required, definition, parent_name)
      return unless definition.name

      name = definition.group_as&.name || definition.name
      schema = build_inline_assembly_schema(definition, parent_name)
      props[name] = grouped_assembly_schema(
        definition, definition.group_as,
        inline_schema: schema,
        min_occurs: min_occurs(definition), max_occurs: max_occurs(definition)
      )
      required << name if min_occurs(definition).positive?
    end

    def grouped_field_schema(definition, group_as, min_occurs: 0,
                             max_occurs: nil)
      base = field_schema(definition)
      return base unless group_as

      grouped_schema(base, group_as, min_occurs: min_occurs,
                                     max_occurs: max_occurs) do
        by_key_field_schema(definition)
      end
    end

    def grouped_assembly_schema(definition, group_as, inline_schema: nil,
                                min_occurs: 0, max_occurs: nil)
      base = inline_schema || { "$ref" => "#/definitions/#{definition.name}" }
      return base unless group_as

      grouped_schema(base, group_as, min_occurs: min_occurs,
                                     max_occurs: max_occurs) do
        key_flag = definition.json_key&.flag_ref
        { "type" => "object",
          "minProperties" => 1,
          "additionalProperties" => by_key_assembly_value(definition,
                                                          key_flag) }
      end
    end

    def grouped_schema(base, group_as, min_occurs:, max_occurs:)
      case group_as.in_json || "SINGLETON_OR_ARRAY"
      when "ARRAY"
        array_schema(base, [min_occurs, 1].max, max_occurs)
      when "SINGLETON_OR_ARRAY"
        branches = []
        branches << base if min_occurs <= 1
        branches << array_schema(base, [min_occurs, 2].max, max_occurs)
        branches.one? ? branches.first : { "anyOf" => branches }
      when "BY_KEY"
        yield
      else
        base
      end
    end

    def array_schema(items, min_items, max_items = nil)
      schema = { "type" => "array", "minItems" => min_items, "items" => items }
      schema["maxItems"] = max_items if max_items && max_items > 1
      schema
    end

    def by_key_field_schema(definition)
      key_flag = definition.json_key&.flag_ref
      value_schema = field_schema(definition, exclude_flags: [key_flag])
      { "type" => "object",
        "minProperties" => 1,
        "additionalProperties" => value_schema }
    end

    def by_key_assembly_value(definition, key_flag)
      return { "$ref" => "#/definitions/#{definition.name}" } unless key_flag

      schema = { "type" => "object" }
      populate_assembly_schema(schema, definition,
                               exclude_flags: [key_flag])
      schema
    end

    # ── Fields ─────────────────────────────────────────────────────────

    def build_field_def_schema(definition)
      name = definition.name
      return @definitions[name] if @definitions.key?(name)

      @definitions[name] = field_schema(definition)
    end

    def field_schema(definition, exclude_flags: [])
      flags = flag_definitions(definition).reject do |flag|
        exclude_flags.include?(flag[:name])
      end
      value_key = definition.json_value_key
      flag_key = definition.json_value_key_flag&.flag_ref

      if flag_key
        return value_key_flag_field_schema(definition, flags, flag_key)
      end

      has_object_form = flags.any?
      scalar = field_scalar_schema(definition)

      return scalar unless has_object_form

      key = value_key || TypeMapper.json_value_key(definition.as_type.to_s)
      value_schema = if definition.collapsible == "yes"
                       { "anyOf" => [scalar, array_schema(scalar, 1)] }
                     else
                       scalar
                     end
      props = { key => value_schema }
      required = [key]
      flags.each do |flag|
        props[flag[:name]] = flag_schema(flag)
        required << flag[:name] if flag[:required].to_s == "yes"
      end
      schema = {
        "type" => "object",
        "properties" => props,
        "required" => required,
        "additionalProperties" => false,
      }
      apply_definition_metadata(schema, definition)
      schema
    end

    def value_key_flag_field_schema(definition, flags, flag_key)
      props = {}
      required = []
      flags.each do |flag|
        next if flag[:name] == flag_key

        props[flag[:name]] = flag_schema(flag)
        required << flag[:name] if flag[:required].to_s == "yes"
      end
      schema = {
        "type" => "object",
        "properties" => props,
        "additionalProperties" => field_scalar_schema(definition),
        "minProperties" => 1,
      }
      schema["required"] = required unless required.empty?
      apply_definition_metadata(schema, definition)
      schema
    end

    def field_scalar_schema(definition)
      schema = type_for(definition.as_type.to_s)
      apply_constraint(schema, definition.constraint)
      apply_definition_metadata(schema, definition)
      schema
    end

    def apply_definition_metadata(schema, definition)
      formal_name = text_of(definition.formal_name)
      description = text_of(definition.description)
      schema["title"] = formal_name if present?(formal_name)
      schema["description"] = description if present?(description)
    end

    # ── Flags ──────────────────────────────────────────────────────────

    def flag_definitions(definition, exclude_flags: [])
      flags = []
      Array(definition.define_flag).each do |flag|
        next if exclude_flags.include?(flag.name)

        flags << {
          name: flag.name,
          as_type: flag.as_type || "string",
          required: flag.required,
          constraint: flag.constraint,
        }
      end
      Array(definition.flag).each do |reference|
        resolved = @index.flag(reference.ref)
        name = reference_name(reference, resolved)
        next if exclude_flags.include?(name)

        flags << {
          name: name,
          as_type: resolved&.as_type || "string",
          required: reference.required || resolved&.required,
          constraint: resolved&.constraint,
        }
      end
      flags.reject { |flag| flag[:name].nil? || flag[:name].empty? }
    end

    def flag_schema(flag)
      schema = type_for(flag[:as_type].to_s)
      apply_constraint(schema, flag[:constraint])
      schema
    end

    # ── Constraints ────────────────────────────────────────────────────

    def apply_constraint(schema, constraint)
      return unless constraint

      Array(constraint.allowed_values).each do |item|
        next unless self_targeted?(allowed_target(item))
        next if item.allow_other == "yes"

        values = Array(item.enum).filter_map(&:value)
        next if values.empty?

        schema["enum"] = values.map { |value| coerce_enum(value, schema["type"]) }
      end

      Array(constraint.matches).each do |match|
        next unless self_targeted?(match_target(match))

        if match.datatype && TYPE_MAP.key?(match.datatype)
          datatype_schema = TYPE_MAP.fetch(match.datatype)
          schema["pattern"] ||= datatype_schema["pattern"]
          schema["format"] ||= datatype_schema["format"]
        end
        schema["pattern"] = match.regex if present?(match.regex)
      end
    end

    def coerce_enum(value, type)
      case type
      when "integer"
        value.match?(/\A-?\d+\z/) ? value.to_i : value
      when "number"
        value.match?(/\A-?\d+(\.\d+)?\z/) ? value.to_f : value
      when "boolean"
        case value
        when "true", "1" then true
        when "false", "0" then false
        else value
        end
      else
        value
      end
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

    # ── Names and values ───────────────────────────────────────────────

    def reference_name(reference, definition, group_as = nil)
      group_as&.name || use_name(reference) || use_name(definition) ||
        reference.ref || definition&.name
    end

    def use_name(object)
      object.use_name&.content
    end

    def min_occurs(object)
      value = object.min_occurs
      value.nil? ? 0 : value.to_i
    end

    def max_occurs(object)
      value = object.max_occurs
      return nil if value.nil? || value.to_s == "unbounded"

      value.to_i
    end

    def type_for(as_type)
      TYPE_MAP[as_type]&.dup || TYPE_MAP["string"].dup
    end

    def present?(value)
      !value.nil? && !value.to_s.empty?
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
  end
end
