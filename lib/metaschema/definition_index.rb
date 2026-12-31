# frozen_string_literal: true

require "set"

module Metaschema
  # Resolves the definitions visible to one Metaschema module: its own
  # top-level definitions plus the definitions of every module it imports,
  # transitively.
  #
  # Precedence matches `ModelGenerator`: a module's own definitions win over
  # imported definitions, and a direct import wins over a transitive one.
  # Cycle detection keeps a self-importing graph finite.
  #
  # The index exposes definitions only. Augment-driven documentation and
  # flag changes remain the model generator's responsibility.
  class DefinitionIndex
    # A parsed module together with the directory its imports resolve
    # against.
    ModuleSource = Struct.new(:root, :base_path)

    attr_reader :metaschema, :base_path, :assemblies, :fields, :flags,
                :root_metaschemas

    def self.resolve(metaschema, base_path: nil)
      new(metaschema, base_path: base_path).tap(&:resolve!)
    end

    def initialize(metaschema, base_path: nil)
      @metaschema = metaschema
      @base_path = base_path
      @assemblies = {}
      @fields = {}
      @flags = {}
      @root_metaschemas = []
      @resolved = false
    end

    def resolve!
      return self if @resolved

      imports = collect_imports(@metaschema, @base_path, Set.new)
      imports.each { |source| merge_definitions(source.root) { |a, b| a || b } }
      merge_definitions(@metaschema) { |_existing, new_def| new_def }
      @root_metaschemas = imports.map(&:root) + [@metaschema]
      @resolved = true
      self
    end

    # Assemblies declaring a `root-name`, in schema generation order.
    def root_assemblies
      assemblies.each_value.select do |definition|
        definition.root_name&.content
      end
    end

    def root_names
      root_assemblies.map { |definition| definition.root_name.content }
    end

    def assembly(name)
      assemblies[name]
    end

    def field(name)
      fields[name]
    end

    def flag(name)
      flags[name]
    end

    private

    def collect_imports(root, base_path, visited)
      imports = root.import
      return [] unless imports

      imports.flat_map do |import_element|
        href = import_element.href
        next [] unless href

        path = import_path(href, base_path || @base_path)
        next [] unless path && File.exist?(path)
        next [] if visited.include?(path)

        visited.add(path)
        imported = Root.from_xml(File.read(path))
        directory = File.dirname(path)
        transitive = collect_imports(imported, directory, visited)
        transitive + [ModuleSource.new(imported, directory)]
      end
    end

    def import_path(href, base_path)
      return nil unless base_path

      File.expand_path(href, base_path)
    end

    def merge_definitions(root)
      root.define_assembly&.each do |definition|
        name = definition.name
        @assemblies[name] = yield(@assemblies[name], definition) if name
      end
      root.define_field&.each do |definition|
        name = definition.name
        @fields[name] = yield(@fields[name], definition) if name
      end
      root.define_flag&.each do |definition|
        name = definition.name
        @flags[name] = yield(@flags[name], definition) if name
      end
    end
  end
end
