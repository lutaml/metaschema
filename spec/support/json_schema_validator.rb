# frozen_string_literal: true

require "date"
require "time"
require "uri"

# A small JSON Schema draft-07 validator covering the subset emitted by
# Metaschema::JsonSchemaGenerator. Specs use it to prove that generated
# schemas accept the PASS fixtures and reject the FAIL fixtures without
# adding a runtime gem dependency.
class JsonSchemaValidator
  def self.validate(instance, schema, root_schema = schema)
    new(root_schema).validate(instance, schema, "$")
  end

  def initialize(root_schema)
    @root_schema = root_schema
  end

  def validate(instance, schema, path)
    return [] unless schema.is_a?(Hash)

    errors = []
    if schema.key?("$ref")
      resolved = resolve_ref(schema["$ref"])
      return ["#{path}: unresolved $ref #{schema['$ref']}"] unless resolved

      errors.concat(validate(instance, resolved, path))
      return errors
    end

    errors.concat(validate_type(instance, schema, path))
    errors.concat(validate_enum(instance, schema, path))
    errors.concat(validate_string(instance, schema, path))
    errors.concat(validate_number(instance, schema, path))
    errors.concat(validate_array(instance, schema, path))
    errors.concat(validate_object(instance, schema, path))
    errors.concat(validate_combinators(instance, schema, path))
    errors
  end

  private

  def resolve_ref(ref)
    return nil unless ref.start_with?("#/")

    ref.sub("#/", "").split("/").reduce(@root_schema) do |node, token|
      token = token.gsub("~1", "/").gsub("~0", "~")
      return nil unless node.is_a?(Hash) && node.key?(token)

      node[token]
    end
  end

  def validate_type(instance, schema, path)
    expected = schema["type"]
    return [] unless expected

    matches = Array(expected).any? { |type| type_matches?(instance, type) }
    matches ? [] : ["#{path}: expected #{expected.inspect}, got #{instance.class}"]
  end

  def type_matches?(instance, type)
    case type
    when "object" then instance.is_a?(Hash)
    when "array" then instance.is_a?(Array)
    when "string" then instance.is_a?(String)
    when "boolean" then [true, false].include?(instance)
    when "null" then instance.nil?
    when "integer"
      instance.is_a?(Integer) ||
        (instance.is_a?(Float) && instance.finite? && instance == instance.floor)
    when "number" then instance.is_a?(Numeric)
    else true
    end
  end

  def validate_enum(instance, schema, path)
    return [] unless schema.key?("enum")
    return [] if schema["enum"].any?(instance)

    ["#{path}: #{instance.inspect} not in enum #{schema['enum'].inspect}"]
  end

  def validate_string(instance, schema, path)
    return [] unless instance.is_a?(String)

    errors = []
    if schema["pattern"]
      regexp = Regexp.new(schema["pattern"])
      unless regexp.match?(instance)
        errors << "#{path}: #{instance.inspect} does not match #{schema['pattern']}"
      end
    end
    if schema["minLength"] && instance.length < schema["minLength"]
      errors << "#{path}: shorter than minLength #{schema['minLength']}"
    end
    if schema["maxLength"] && instance.length > schema["maxLength"]
      errors << "#{path}: longer than maxLength #{schema['maxLength']}"
    end
    if schema["format"] && !format_matches?(instance, schema["format"])
      errors << "#{path}: #{instance.inspect} is not a valid #{schema['format']}"
    end
    errors
  end

  def format_matches?(value, format)
    case format
    when "uri"
      uri = URI.parse(value)
      !uri.scheme.nil?
    when "uri-reference"
      URI.parse(value)
      !value.match?(/\s/)
    when "email"
      value.include?("@")
    when "ipv4"
      value.match?(/\A\d{1,3}(\.\d{1,3}){3}\z/) &&
        value.split(".").all? { |part| part.to_i <= 255 }
    when "date"
      Date.iso8601(value)
      true
    when "date-time"
      Time.iso8601(value)
      true
    else
      true
    end
  rescue ArgumentError, URI::InvalidURIError
    false
  end

  def validate_number(instance, schema, path)
    return [] unless instance.is_a?(Numeric)

    errors = []
    if schema["minimum"] && instance < schema["minimum"]
      errors << "#{path}: #{instance} below minimum #{schema['minimum']}"
    end
    if schema["maximum"] && instance > schema["maximum"]
      errors << "#{path}: #{instance} above maximum #{schema['maximum']}"
    end
    errors
  end

  def validate_array(instance, schema, path)
    return [] unless instance.is_a?(Array)

    errors = []
    if schema["minItems"] && instance.length < schema["minItems"]
      errors << "#{path}: #{instance.length} items below minItems #{schema['minItems']}"
    end
    if schema["maxItems"] && instance.length > schema["maxItems"]
      errors << "#{path}: #{instance.length} items above maxItems #{schema['maxItems']}"
    end
    if schema["items"].is_a?(Hash)
      instance.each_with_index do |item, index|
        errors.concat(validate(item, schema["items"], "#{path}[#{index}]"))
      end
    end
    errors
  end

  def validate_object(instance, schema, path)
    return [] unless instance.is_a?(Hash)

    errors = []
    Array(schema["required"]).each do |name|
      unless instance.key?(name)
        errors << "#{path}: missing required property #{name.inspect}"
      end
    end
    if schema["minProperties"] && instance.length < schema["minProperties"]
      errors << "#{path}: #{instance.length} properties below " \
                "minProperties #{schema['minProperties']}"
    end
    if schema["maxProperties"] && instance.length > schema["maxProperties"]
      errors << "#{path}: #{instance.length} properties above " \
                "maxProperties #{schema['maxProperties']}"
    end

    properties = schema["properties"] || {}
    pattern_properties = schema["patternProperties"] || {}
    instance.each do |key, value|
      matched = false
      if properties.key?(key)
        matched = true
        errors.concat(validate(value, properties[key], "#{path}.#{key}"))
      end
      pattern_properties.each do |pattern, subschema|
        next unless Regexp.new(pattern).match?(key.to_s)

        matched = true
        errors.concat(validate(value, subschema, "#{path}.#{key}"))
      end
      next if matched

      additional = schema.fetch("additionalProperties", true)
      if additional == false
        errors << "#{path}: unexpected property #{key.inspect}"
      elsif additional.is_a?(Hash)
        errors.concat(validate(value, additional, "#{path}.#{key}"))
      end
    end
    errors
  end

  def validate_combinators(instance, schema, path)
    errors = []
    schema["allOf"]&.each do |subschema|
      errors.concat(validate(instance, subschema, path))
    end
    if schema["anyOf"]
      matches = schema["anyOf"].count do |subschema|
        validate(instance, subschema, path).empty?
      end
      errors << "#{path}: matches none of anyOf" if matches.zero?
    end
    if schema["oneOf"]
      matches = schema["oneOf"].count do |subschema|
        validate(instance, subschema, path).empty?
      end
      errors << "#{path}: matched #{matches} oneOf branches" unless matches == 1
    end
    if schema["not"] && validate(instance, schema["not"], path).empty?
      errors << "#{path}: matched forbidden not schema"
    end
    errors
  end
end
