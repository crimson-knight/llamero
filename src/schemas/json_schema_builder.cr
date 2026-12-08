require "json"

# Splits a union for `Llamero::JsonSchemaBuilder`. It stands outside `Llamero`
# because a macro writes each member by name, and an app's own `Provider` must
# not be read as `Llamero::Provider`.
#
# :nodoc:
module LlameroUnionMembers
  def self.build_schemas(builder, type : U.class) : Array(JSON::Any) forall U
    {% begin %}
      [
        {% for member in U.union_types.reject { |candidate| candidate == Nil } %}
          builder.build_type_schema({{ member }}),
        {% end %}
      ]
    {% end %}
  end
end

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
      add_object_schema

      # Add definitions if any nested objects were encountered
      unless @definitions.empty?
        @schema["$defs"] = JSON::Any.new(@definitions)
      end

      @schema
    end

    # Describes the class itself, without the parts only a whole document has.
    protected def add_object_schema : Hash(String, JSON::Any)
      @schema["title"] = JSON::Any.new(T.name.split("::").last)
      @schema["type"] = JSON::Any.new("object")

      properties = {} of String => JSON::Any
      required = [] of JSON::Any

      {% begin %}
        {% for ivar in T.instance_vars.reject { |candidate| (field = candidate.annotation(::JSON::Field)) && (field[:ignore] || field[:ignore_deserialize]) } %}
          {% field = ivar.annotation(::JSON::Field) %}
          {% json_name = ((field && field[:key]) || ivar.name).id.stringify %}

          properties[{{ json_name }}] = build_type_schema(typeof(Pointer(T).null.value.@{{ ivar.name }}))

          # Add to required array if not nilable
          {% unless ivar.type.nilable? %}
            required << JSON::Any.new({{ json_name }})
          {% end %}
        {% end %}
      {% end %}

      @schema["properties"] = JSON::Any.new(properties)
      @schema["required"] = JSON::Any.new(required) unless required.empty?
      @schema["additionalProperties"] = JSON::Any.new(false)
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

    # Builds the schema for any type. A union of several types becomes `anyOf`.
    #
    # Types are passed on with `typeof`, never by name: in this namespace an
    # app's own `Provider` would mean `Llamero::Provider`. The `not_nil!` calls
    # sit inside `typeof`, so they never run.
    #
    # :nodoc:
    def build_type_schema(type : U.class) : JSON::Any forall U
      {% begin %}
        {% member_types = U.union_types.reject { |member| member == Nil } %}
        {% is_nilable = U.nilable? %}
        {% member = member_types.first %}
        {% if member_types.empty? %}
          JSON::Any.new({"type" => JSON::Any.new("null")})
        {% elsif member_types.size > 1 %}
          build_choice_schema(LlameroUnionMembers.build_schemas(self, U), {{ is_nilable }})
        {% elsif member <= String %}
          build_string_schema({{ is_nilable }})
        {% elsif member <= Int8 || member <= Int16 || member <= Int32 || member <= Int64 || member <= UInt8 || member <= UInt16 || member <= UInt32 || member <= UInt64 %}
          build_integer_schema({{ is_nilable }})
        {% elsif member <= Float32 || member <= Float64 %}
          build_number_schema({{ is_nilable }})
        {% elsif member <= Bool %}
          build_boolean_schema({{ is_nilable }})
        {% elsif member <= Time %}
          build_datetime_schema({{ is_nilable }})
        {% elsif member < Enum && !member.annotation(Flags) %}
          build_enum_schema({{ member.constants.map(&.stringify.underscore) }}, {{ is_nilable }})
        {% elsif member < Enum %}
          build_flags_schema({{ member.constants.map(&.stringify.underscore).reject { |name| name == "none" || name == "all" } }}, {{ is_nilable }})
        {% elsif member < Hash %}
          build_hash_schema(typeof(Pointer(U).null.value.not_nil!.first_value), {{ is_nilable }})
        {% elsif member < Array || member < Set %}
          build_array_schema(typeof(Pointer(U).null.value.not_nil!.first), {{ is_nilable }})
        {% elsif member <= Llamero::BaseGrammar %}
          build_object_ref_schema(typeof(Pointer(U).null.value.not_nil!), {{ is_nilable }})
        {% else %}
          # Fallback for unknown types - treat as string
          build_string_schema({{ is_nilable }})
        {% end %}
      {% end %}
    end

    # One of several schemas, or null.
    private def build_choice_schema(list_of_choices : Array(JSON::Any), is_nilable : Bool) : JSON::Any
      list_of_choices << JSON::Any.new({"type" => JSON::Any.new("null")}) if is_nilable
      list_of_choices = list_of_choices.uniq
      return list_of_choices.first if list_of_choices.size == 1
      JSON::Any.new({"anyOf" => JSON::Any.new(list_of_choices)})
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
      build_choice_schema([list_schema], is_nilable)
    end

    # A Crystal Hash is an object with free-form keys and one type of value.
    # OpenAI's strict mode has no such object and refuses the request.
    private def build_hash_schema(value_type : V.class, is_nilable : Bool) : JSON::Any forall V
      value_schema = {% if V == JSON::Any %} JSON::Any.new({} of String => JSON::Any) {% else %} build_type_schema(value_type) {% end %}
      hash_schema = JSON::Any.new({"type" => JSON::Any.new("object"), "additionalProperties" => value_schema})
      build_choice_schema([hash_schema], is_nilable)
    end

    private def build_array_schema(item_type : V.class, is_nilable : Bool) : JSON::Any forall V
      array_schema = JSON::Any.new({"type" => JSON::Any.new("array"), "items" => build_type_schema(item_type)})
      build_choice_schema([array_schema], is_nilable)
    end

    private def build_object_ref_schema(object_type : V.class, is_nilable : Bool) : JSON::Any forall V
      definition_name = V.name.gsub("::", "_")

      unless @definitions.has_key?(definition_name)
        nested_builder = JsonSchemaBuilder(V).new(object_type)
        # Shared, and listed before its fields are read, so a type that holds
        # itself refers back here.
        nested_builder.definitions = @definitions
        @definitions[definition_name] = JSON::Any.new(nested_builder.schema)
        nested_builder.add_object_schema
      end

      ref_schema = JSON::Any.new({"$ref" => JSON::Any.new("#/$defs/#{definition_name}")})
      build_choice_schema([ref_schema], is_nilable)
    end
  end
end
