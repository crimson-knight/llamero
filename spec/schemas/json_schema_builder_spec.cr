require "../spec_helper"

enum TestTicketStatus
  Open
  InProgress
end

@[Flags]
enum TestTicketLabels
  Bug
  Billing
end

class TestCollectionGrammar < Llamero::BaseGrammar
  property maybe_texts : Hash(String, String?) = {} of String => String?
  property mixed : Hash(String, Int32 | String) = {} of String => Int32 | String
  property anything : Hash(String, JSON::Any) = {} of String => JSON::Any
  property unique_names : Set(String) = Set(String).new
  property labels : TestTicketLabels = TestTicketLabels::None
  @[JSON::Field(key: "firstName")]
  property first_name : String = ""
  @[JSON::Field(ignore: true)]
  property cache : Hash(String, String) = {} of String => String
end

class TestTicketGrammar < Llamero::BaseGrammar
  property status : TestTicketStatus = TestTicketStatus::Open
  property previous_status : TestTicketStatus? = nil
  property counts_by_label : Hash(String, Int32) = {} of String => Int32
  property notes : Hash(String, String)? = nil
end

describe Llamero::JsonSchemaBuilder do
  describe "#build" do
    it "generates schema for simple grammar with primitives" do
      schema = TestPersonGrammar.to_json_schema

      schema["type"]?.should eq(JSON::Any.new("object"))
      schema["additionalProperties"]?.should eq(JSON::Any.new(false))

      properties = schema["properties"]?.try(&.as_h)
      properties.should_not be_nil

      if props = properties
        props["name"]?.try(&.as_h).try(&.["type"]?).should eq(JSON::Any.new("string"))
        props["age"]?.try(&.as_h).try(&.["type"]?).should eq(JSON::Any.new("integer"))
      end
    end

    it "includes required properties" do
      schema = TestPersonGrammar.to_json_schema

      required = schema["required"]?.try(&.as_a.map(&.as_s))
      required.should_not be_nil

      if req = required
        req.should contain("name")
        req.should contain("age")
      end
    end

    it "generates schema with arrays" do
      schema = TestAnalysisGrammar.to_json_schema

      properties = schema["properties"]?.try(&.as_h)
      properties.should_not be_nil

      if props = properties
        tags_schema = props["tags"]?.try(&.as_h)
        tags_schema.should_not be_nil

        if ts = tags_schema
          ts["type"]?.should eq(JSON::Any.new("array"))
          items = ts["items"]?.try(&.as_h)
          items.try(&.["type"]?).should eq(JSON::Any.new("string"))
        end
      end
    end

    it "generates schema with float types" do
      schema = TestAnalysisGrammar.to_json_schema

      properties = schema["properties"]?.try(&.as_h)
      properties.should_not be_nil

      if props = properties
        score_schema = props["score"]?.try(&.as_h)
        score_schema.should_not be_nil

        if ss = score_schema
          ss["type"]?.should eq(JSON::Any.new("number"))
        end
      end
    end

    it "generates schema with nested objects" do
      schema = NestedGrammar.to_json_schema

      properties = schema["properties"]?.try(&.as_h)
      properties.should_not be_nil

      if props = properties
        person_schema = props["person"]?.try(&.as_h)
        person_schema.should_not be_nil
      end

      # Should have $defs for nested types
      defs = schema["$defs"]?.try(&.as_h)
      defs.should_not be_nil
    end

    it "lists enum members the way Crystal writes them to JSON" do
      properties = TestTicketGrammar.to_json_schema["properties"]

      properties["status"].to_json.should eq(%({"type":"string","enum":["open","in_progress"]}))
      properties["previous_status"].to_json.should eq(%({"type":["string","null"],"enum":["open","in_progress",null]}))
      TestTicketStatus::InProgress.to_json.should eq(%("in_progress"))
    end

    it "describes a Hash as an object with free-form keys" do
      properties = TestTicketGrammar.to_json_schema["properties"]

      properties["counts_by_label"].to_json.should eq(%({"type":"object","additionalProperties":{"type":"integer"}}))
      properties["notes"].to_json.should eq(%({"anyOf":[{"type":"object","additionalProperties":{"type":"string"}},{"type":"null"}]}))
    end

    it "describes nilable, mixed and free Hash values, sets and flags" do
      properties = TestCollectionGrammar.to_json_schema["properties"]

      properties["maybe_texts"]["additionalProperties"].to_json.should eq(%({"type":["string","null"]}))
      properties["mixed"]["type"].should eq("object")
      properties["anything"]["additionalProperties"].to_json.should eq("{}")
      properties["unique_names"].to_json.should eq(%({"type":"array","items":{"type":"string"}}))
      properties["labels"].to_json.should eq(%({"type":"array","items":{"type":"string","enum":["bug","billing"]}}))
      TestTicketLabels.from_json(%(["bug","billing"])).should eq(TestTicketLabels::All)
    end

    it "uses each field's JSON name and leaves out ignored fields" do
      schema = TestCollectionGrammar.to_json_schema

      schema["properties"].as_h.has_key?("firstName").should be_true
      schema["properties"].as_h.has_key?("first_name").should be_false
      schema["properties"].as_h.has_key?("cache").should be_false
      schema["required"].as_a.should contain("firstName")
    end

    it "includes schema version" do
      schema = TestPersonGrammar.to_json_schema
      schema_val = schema["$schema"]?.try(&.as_s)
      schema_val.should_not be_nil
      schema_val.not_nil!.should contain("json-schema.org")
    end
  end

  describe "#to_json_schema_string" do
    it "returns valid JSON string" do
      json_str = TestPersonGrammar.to_json_schema_string

      # Should be valid JSON
      parsed = JSON.parse(json_str)
      parsed["type"]?.should eq(JSON::Any.new("object"))
    end
  end
end
