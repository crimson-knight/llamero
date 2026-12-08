require "json"

module Llamero
  # Builds JSON Schema from Crystal classes that inherit from BaseGrammar.
  # This enables structured output validation with API providers like OpenAI, Anthropic, etc.
  #
  # The builder uses compile-time macros to introspect class properties and generate
  # a corresponding JSON Schema that can be sent to API providers.
  #
  # Usage:
  # ```
  # class PersonInfo < Llamero::BaseGrammar
  #   property name : String = ""
  #   property age : Int32 = 0
  #   property email : String? = nil
  # end
  #
  # schema = Llamero::JsonSchemaBuilder.new(PersonInfo).build
  # # => {"type": "object", "properties": {...}, "required": [...]}
  # ```
  class JsonSchemaBuilder(T)
    # The schema being built
    property schema : Hash(String, JSON::Any) = {} of String => JSON::Any

    # Definitions for nested objects (using $defs for JSON Schema draft-07+)
    property definitions : Hash(String, JSON::Any) = {} of String => JSON::Any

    def initialize(@klass : T.class)
    end

    # Build the JSON Schema for the class
    def build : Hash(String, JSON::Any)
      @schema["$schema"] = JSON::Any.new("http://json-schema.org/draft-07/schema#")
      @schema["title"] = JSON::Any.new(T.name.split("::").last)
      @schema["type"] = JSON::Any.new("object")

      properties = {} of String => JSON::Any
      required = [] of JSON::Any

      {% begin %}
        {% for ivar in T.instance_vars.reject { |candidate| (field = candidate.annotation(::JSON::Field)) && (field[:ignore] || field[:ignore_deserialize]) } %}
          {% field = ivar.annotation(::JSON::Field) %}
          {% json_name = ((field && field[:key]) || ivar.name).id.stringify %}
          {% resolved_type = ivar.type.resolve %}
          {% is_nilable = resolved_type.nilable? %}
          {% non_nil_type = resolved_type.union_types.reject { |t| t == Nil }.first %}

          # Add to properties
          properties[{{ json_name }}] = build_type_schema(
            {{ non_nil_type }},
            {{ is_nilable }}
          )

          # Add to required array if not nilable
          {% unless is_nilable %}
            required << JSON::Any.new({{ json_name }})
          {% end %}
        {% end %}
      {% end %}

      @schema["properties"] = JSON::Any.new(properties)
      @schema["required"] = JSON::Any.new(required) unless required.empty?
      @schema["additionalProperties"] = JSON::Any.new(false)

      # Add definitions if any nested objects were encountered
      unless @definitions.empty?
        @schema["$defs"] = JSON::Any.new(@definitions)
      end

      @schema
    end

    # Build schema to IO for compatibility with grammar interface
    def build_to_io : IO
      io = IO::Memory.new
      io << build.to_json
      io.rewind
      io
    end

    # Convert schema to JSON string
    def to_json : String
      build.to_json
    end

    # Build schema for a specific type
    private macro build_type_schema(type, is_nilable)
      {% resolved = type.resolve %}
      {% if resolved <= String %}
        build_string_schema({{ is_nilable }})
      {% elsif resolved <= Int8 || resolved <= Int16 || resolved <= Int32 || resolved <= Int64 || resolved <= UInt8 || resolved <= UInt16 || resolved <= UInt32 || resolved <= UInt64 %}
        build_integer_schema({{ is_nilable }})
      {% elsif resolved <= Float32 || resolved <= Float64 %}
        build_number_schema({{ is_nilable }})
      {% elsif resolved <= Bool %}
        build_boolean_schema({{ is_nilable }})
      {% elsif resolved <= Time %}
        build_datetime_schema({{ is_nilable }})
      {% elsif resolved < Enum && !resolved.annotation(Flags) %}
        build_enum_schema({{ resolved.constants.map(&.stringify.underscore) }}, {{ is_nilable }})
      {% elsif resolved < Enum %}
        build_flags_schema({{ resolved.constants.map(&.stringify.underscore).reject { |name| name == "none" || name == "all" } }}, {{ is_nilable }})
      {% elsif resolved < Hash %}
        build_hash_schema({{ type }}, {{ is_nilable }})
      {% elsif resolved < Array || resolved < Set %}
        build_array_schema({{ type }}, {{ is_nilable }})
      {% elsif resolved <= Llamero::BaseGrammar %}
        build_object_ref_schema({{ type }}, {{ is_nilable }})
      {% else %}
        # Fallback for unknown types - treat as string
        build_string_schema({{ is_nilable }})
      {% end %}
    end

    private def build_string_schema(is_nilable : Bool) : JSON::Any
      if is_nilable
        JSON::Any.new({"type" => JSON::Any.new(["string", "null"].map { |t| JSON::Any.new(t) })})
      else
        JSON::Any.new({"type" => JSON::Any.new("string")})
      end
    end

    private def build_integer_schema(is_nilable : Bool) : JSON::Any
      if is_nilable
        JSON::Any.new({"type" => JSON::Any.new(["integer", "null"].map { |t| JSON::Any.new(t) })})
      else
        JSON::Any.new({"type" => JSON::Any.new("integer")})
      end
    end

    private def build_number_schema(is_nilable : Bool) : JSON::Any
      if is_nilable
        JSON::Any.new({"type" => JSON::Any.new(["number", "null"].map { |t| JSON::Any.new(t) })})
      else
        JSON::Any.new({"type" => JSON::Any.new("number")})
      end
    end

    private def build_boolean_schema(is_nilable : Bool) : JSON::Any
      if is_nilable
        JSON::Any.new({"type" => JSON::Any.new(["boolean", "null"].map { |t| JSON::Any.new(t) })})
      else
        JSON::Any.new({"type" => JSON::Any.new("boolean")})
      end
    end

    private def build_datetime_schema(is_nilable : Bool) : JSON::Any
      schema = {"type" => JSON::Any.new("string"), "format" => JSON::Any.new("date-time")}
      if is_nilable
        schema["type"] = JSON::Any.new(["string", "null"].map { |t| JSON::Any.new(t) })
      end
      JSON::Any.new(schema)
    end

    # A Crystal enum is one of its member names, spelled the way `Enum#to_json`
    # writes them.
    private def build_enum_schema(list_of_names : Array(String), is_nilable : Bool) : JSON::Any
      list_of_values = list_of_names.map { |name| JSON::Any.new(name) }
      type = JSON::Any.new("string")
      if is_nilable
        list_of_values << JSON::Any.new(nil)
        type = JSON::Any.new([JSON::Any.new("string"), JSON::Any.new("null")])
      end
      JSON::Any.new({"type" => type, "enum" => JSON::Any.new(list_of_values)})
    end

    # A flags enum is written as a list of member names.
    private def build_flags_schema(list_of_names : Array(String), is_nilable : Bool) : JSON::Any
      list_schema = JSON::Any.new({"type" => JSON::Any.new("array"), "items" => build_enum_schema(list_of_names, false)})
      return list_schema unless is_nilable
      JSON::Any.new({"anyOf" => JSON::Any.new([list_schema, JSON::Any.new({"type" => JSON::Any.new("null")})])})
    end

    # A Crystal Hash is an object with free-form keys and one kind of value.
    # OpenAI's strict mode has no such object and refuses the request.
    private macro build_hash_schema(hash_type, is_nilable)
      {% value_type = hash_type.resolve.type_vars.last %}
      hash_schema = JSON::Any.new({
        "type"                 => JSON::Any.new("object"),
        {% if value_type == JSON::Any %}
          "additionalProperties" => JSON::Any.new({} of String => JSON::Any),
        {% else %}
          "additionalProperties" => build_type_schema({{ value_type.union_types.reject { |type| type == Nil }.first }}, {{ value_type.nilable? }}),
        {% end %}
      })
      {% if is_nilable %}
        JSON::Any.new({
          "anyOf" => JSON::Any.new([hash_schema, JSON::Any.new({"type" => JSON::Any.new("null")})]),
        })
      {% else %}
        hash_schema
      {% end %}
    end

    private macro build_array_schema(array_type, is_nilable)
      {% item_types = array_type.type_vars %}
      {% if item_types.size > 0 %}
        {% item_type = item_types.first %}
        items_schema = build_type_schema({{ item_type }}, false)
        schema = {
          "type" => JSON::Any.new("array"),
          "items" => items_schema
        }
        {% if is_nilable %}
          # For nilable arrays, wrap in anyOf
          JSON::Any.new({
            "anyOf" => JSON::Any.new([
              JSON::Any.new(schema),
              JSON::Any.new({"type" => JSON::Any.new("null")})
            ])
          })
        {% else %}
          JSON::Any.new(schema)
        {% end %}
      {% else %}
        # Array without type parameter - use any items
        JSON::Any.new({"type" => JSON::Any.new("array")})
      {% end %}
    end

    private macro build_object_ref_schema(object_type, is_nilable)
      # Add the object definition if not already present
      def_name = {{ object_type.stringify.split("::").last }}

      unless @definitions.has_key?(def_name)
        # Build nested object schema
        nested_builder = JsonSchemaBuilder({{ object_type }}).new({{ object_type }})
        nested_schema = nested_builder.build

        # Remove $schema from nested definitions
        nested_schema.delete("$schema")

        @definitions[def_name] = JSON::Any.new(nested_schema)

        # Merge any nested definitions
        nested_builder.definitions.each do |k, v|
          @definitions[k] = v unless @definitions.has_key?(k)
        end
      end

      ref_schema = {"$ref" => JSON::Any.new("#/$defs/#{def_name}")}

      {% if is_nilable %}
        JSON::Any.new({
          "anyOf" => JSON::Any.new([
            JSON::Any.new(ref_schema),
            JSON::Any.new({"type" => JSON::Any.new("null")})
          ])
        })
      {% else %}
        JSON::Any.new(ref_schema)
      {% end %}
    end
  end
end
