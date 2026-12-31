#!/usr/bin/env ruby
# frozen_string_literal: true

# Measures the Metaschema/OSCAL pipeline end to end and prints reproducible
# metrics: Metaschema XML -> parsed model -> generated Ruby classes and
# emitted source -> LML bundle -> XSD and JSON Schema -> validation and
# JSON/YAML round-trip of an instance document.
#
# Usage:
#   bin/pipeline_metrics.rb [METASCHEMA] [XML_INSTANCE] [--json]
#
# Defaults to the vendored OSCAL catalog metaschema and the abc-simple
# catalog instance. Requires the development bundle (bundle exec).

require "json"
require "nokogiri"

require_relative "../lib/metaschema"
require "lutaml/model"

module PipelineMetrics
  DEFAULT_METASCHEMA =
    "spec/fixtures/oscal/src/metaschema/oscal_catalog_metaschema.xml"
  DEFAULT_INSTANCE =
    "spec/fixtures/oscal/src/specifications/profile-resolution/" \
    "requirement-tests/catalogs/abc-simple_catalog.xml"
  IGNORED_REPORT_KEYS = %w[environment inputs].freeze

  module_function

  def measure
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = yield
    elapsed = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000
    [result, elapsed.round(2)]
  end

  def run(metaschema_path, instance_path)
    metrics = {
      "environment" => environment,
      "inputs" => {
        "metaschema" => metaschema_path,
        "instance" => instance_path,
      },
    }

    xml = File.read(metaschema_path)
    root, metrics_ms = measure { Metaschema::Root.from_xml(xml) }
    metrics["metaschema_parse_ms"] = metrics_ms
    metrics["schema_name"] = text(root.schema_name)
    metrics["schema_version"] = text(root.schema_version)

    roundtripped, metrics_ms = measure do
      root.to_xml(pretty: true, declaration: true, encoding: "utf-8")
    end
    metrics["metaschema_roundtrip_ms"] = metrics_ms
    metrics["metaschema_roundtrip_bytes"] = roundtripped.bytesize

    classes, metrics_ms = measure do
      Metaschema::ModelGenerator.generate_from_metaschema(
        root, base_path: File.dirname(File.expand_path(metaschema_path))
      )
    end
    metrics["model_generate_ms"] = metrics_ms
    metrics["generated_assemblies"] = classes.keys.count do |key|
      key.start_with?("Assembly_")
    end
    metrics["generated_fields"] = classes.keys.count do |key|
      key.start_with?("Field_")
    end
    metrics["generated_classes"] = classes.size

    source, metrics_ms = measure do
      Metaschema::ModelGenerator.to_ruby_source(
        metaschema_path, module_name: "PipelineMetricsModels"
      ).values.first
    end
    metrics["ruby_source_emit_ms"] = metrics_ms
    metrics["ruby_source_bytes"] = source.bytesize
    metrics["ruby_source_class_count"] = source.scan(/class \w+ < Base/).length
    metrics["ruby_source_parse_ok"] = begin
      RubyVM::AbstractSyntaxTree.parse(source)
      true
    rescue SyntaxError
      false
    end

    exporter, metrics_ms = measure do
      Metaschema::LmlModelExporter.export_from_file(metaschema_path)
    end
    metrics["lml_export_ms"] = metrics_ms
    metrics["lml_models"] = exporter.model_ids.length
    metrics["lml_roots"] = exporter.root_ids
    metrics["lml_bundle_bytes"] = exporter.to_json.bytesize
    metrics["lml_checksum"] = exporter.checksum
    metrics["lml_materialization_roundtrip_ok"] = exporter
      .verify_materialization.checksum == exporter.checksum

    xsd, metrics_ms = measure do
      Metaschema::XsdSchemaGenerator.generate_from_file(metaschema_path)
    end
    metrics["xsd_generate_ms"] = metrics_ms
    metrics["xsd_bytes"] = xsd.bytesize
    schema, metrics_ms = measure { Nokogiri::XML::Schema(xsd) }
    metrics["xsd_compile_ms"] = metrics_ms

    json_schema, metrics_ms = measure do
      Metaschema::JsonSchemaGenerator.generate_from_file(metaschema_path)
    end
    metrics["json_schema_generate_ms"] = metrics_ms
    metrics["json_schema_definitions"] = (json_schema["definitions"] || {}).size
    metrics["json_schema_bytes"] = JSON.generate(json_schema).bytesize

    root_keys = Metaschema::DefinitionIndex
      .resolve(root, base_path: File.dirname(File.expand_path(metaschema_path)))
      .root_assemblies
      .filter_map { |definition| "Assembly_#{definition.name.gsub('-', '_')}" }
    instance_key = root_keys.first
    instance_klass = classes[instance_key] if instance_key

    if instance_klass && instance_path && File.exist?(instance_path)
      instance_xml = File.read(instance_path)
      source_errors, metrics_ms = measure do
        schema.validate(Nokogiri::XML(instance_xml))
      end
      metrics["xsd_validate_source_ms"] = metrics_ms
      metrics["xsd_source_validation_errors"] = source_errors.length

      instance, metrics_ms = measure { instance_klass.from_xml(instance_xml) }
      metrics["instance_from_xml_ms"] = metrics_ms

      xml_out, metrics_ms = measure do
        instance_klass.to_xml(instance, pretty: true, declaration: true,
                                        encoding: "utf-8")
      end
      metrics["instance_to_xml_ms"] = metrics_ms
      metrics["instance_to_xml_bytes"] = xml_out.bytesize
      reparsed, = measure { instance_klass.from_xml(xml_out) }
      metrics["instance_xml_roundtrip_ok"] = !reparsed.nil?

      json_out, metrics_ms = measure { instance_klass.to_json(instance) }
      metrics["instance_to_json_ms"] = metrics_ms
      metrics["instance_json_bytes"] = json_out.bytesize
      from_json, metrics_ms = measure { instance_klass.from_json(json_out) }
      metrics["instance_from_json_ms"] = metrics_ms
      json_again, = measure { instance_klass.to_json(from_json) }
      metrics["instance_json_roundtrip_stable"] = json_out == json_again

      yaml_out, metrics_ms = measure { instance_klass.to_yaml(instance) }
      metrics["instance_to_yaml_ms"] = metrics_ms
      metrics["instance_yaml_bytes"] = yaml_out.bytesize
      from_yaml, metrics_ms = measure { instance_klass.from_yaml(yaml_out) }
      metrics["instance_from_yaml_ms"] = metrics_ms
      yaml_again, = measure { instance_klass.to_yaml(from_yaml) }
      metrics["instance_yaml_roundtrip_stable"] = yaml_out == yaml_again

      validation_errors, metrics_ms = measure do
        schema.validate(Nokogiri::XML(xml_out))
      end
      metrics["xsd_validate_model_xml_ms"] = metrics_ms
      metrics["xsd_model_xml_validation_errors"] = validation_errors.length
      metrics["xsd_model_xml_validation_messages"] = validation_errors
        .first(3).map(&:message)
    end

    metrics
  end

  def environment
    {
      "ruby" => RUBY_VERSION,
      "platform" => RUBY_PLATFORM,
      "metaschema" => Metaschema::VERSION,
      "lutaml" => Gem.loaded_specs["lutaml"]&.version&.to_s ||
        Lutaml::Model::VERSION.to_s,
    }
  end

  def text(value)
    return nil if value.nil?
    return value if value.is_a?(String)

    if value.is_a?(Lutaml::Model::Serializable) &&
        value.class.attributes.key?(:content)
      content = value.content
      return content.join if content.is_a?(Array)

      return content.to_s
    end

    value.to_s
  end

  def print_report(metrics)
    puts "# Metaschema pipeline metrics"
    puts
    puts "Environment: `#{metrics['environment'].inspect}`"
    puts
    puts "| Metric | Value |"
    puts "|--------|-------|"
    metrics.each do |key, value|
      next if IGNORED_REPORT_KEYS.include?(key)

      puts "| `#{key}` | `#{value.is_a?(Array) || value.is_a?(Hash) ? value.inspect : value}` |"
    end
  end
end

if $PROGRAM_NAME == __FILE__
  args = ARGV.dup
  json_output = args.delete("--json")
  metaschema_path = args[0] || PipelineMetrics::DEFAULT_METASCHEMA
  instance_path = args[1] || PipelineMetrics::DEFAULT_INSTANCE
  metrics = PipelineMetrics.run(metaschema_path, instance_path)
  if json_output
    puts JSON.pretty_generate(metrics)
  else
    PipelineMetrics.print_report(metrics)
  end
end
