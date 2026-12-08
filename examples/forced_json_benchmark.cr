# Forced JSON against only asking for JSON, on a real model.
#
#   crystal build --release examples/forced_json_benchmark.cr
#   ./forced_json_benchmark MODEL_DIRECTORY [RUNS]
#
# Both arms get the same messages, sampling temperature and token limit, in
# alternating order. A run passes when every field has the right value; each
# run gets three tries, and the clock runs until it passes or gives up.
require "../src/llamero"

enum BenchmarkPriority
  Low
  Normal
  Urgent
end

class BenchmarkInvoice < Llamero::BaseGrammar
  property number : String = ""
  property customer : String = ""
  property total_cents : Int32 = 0
  property currency : String = ""
  property paid : Bool = false
end

class BenchmarkAddress < Llamero::BaseGrammar
  property city : String = ""
  property state : String = ""
end

class BenchmarkContact < Llamero::BaseGrammar
  property name : String = ""
  property email : String = ""
  property address : BenchmarkAddress = BenchmarkAddress.new(JSON::PullParser.new("{}"))
  property tags : Array(String) = [] of String
end

class BenchmarkTicket < Llamero::BaseGrammar
  property title : String = ""
  property priority : BenchmarkPriority = BenchmarkPriority::Low
  property assignee : String? = nil
  property minutes_by_person : Hash(String, Int32) = {} of String => Int32
end

class BenchmarkCode < Llamero::BaseGrammar
  property explanation : String = ""
  property code : String = ""
end

record Tally, passed : Int32 = 0, passed_first : Int32 = 0, tries : Int32 = 0, unreadable : Int32 = 0,
  milliseconds : Float64 = 0.0, tokens : Int32 = 0, generation_ms : Float64 = 0.0

TRIES       =       3
TEMPERATURE = 0.7_f32
MAX_TOKENS  =     600

def run_once(session, question : String, schema : T.class, forced : Bool, tally : Tally, & : T -> Bool) : Tally forall T
  started = Time.instant
  TRIES.times do |index|
    tally = tally.copy_with(tries: tally.tries + 1)
    begin
      response = session.chat_structured([Llamero::Message.user(question)], schema, TEMPERATURE, MAX_TOKENS, force_schema: forced)
      abort "the bridge did not honor force_schema: #{forced}; rebuild it" unless response.schema_forced? == forced
      answer = response.parsed
      passed = !answer.nil? && yield(answer)
    rescue Llamero::Native::StructuredParseError
      tally = tally.copy_with(unreadable: tally.unreadable + 1)
      passed = false
    end
    if metrics = session.last_generation_metrics
      tally = tally.copy_with(tokens: tally.tokens + metrics.output_tokens, generation_ms: tally.generation_ms + metrics.total_time_ms)
    end
    if passed
      tally = tally.copy_with(passed: tally.passed + 1, passed_first: tally.passed_first + (index == 0 ? 1 : 0))
      break
    end
  end
  tally.copy_with(milliseconds: tally.milliseconds + (Time.instant - started).total_milliseconds)
end

def compare(session, name : String, runs : Int32, question : String, schema : T.class, &check : T -> Bool) forall T
  tallies = {true => Tally.new, false => Tally.new}
  runs.times do |run|
    (run.even? ? [true, false] : [false, true]).each do |forced|
      tallies[forced] = run_once(session, question, schema, forced, tallies[forced]) { |answer| check.call(answer) }
    end
  end
  tallies.each do |forced, tally|
    puts "#{name.ljust(8)} #{forced ? "forced" : "asked "}  passed #{tally.passed}/#{runs}  first try #{tally.passed_first}/#{runs}  " \
         "unreadable #{tally.unreadable}/#{tally.tries}  #{(tally.milliseconds / runs).round.to_i} ms per run  " \
         "#{tally.tokens // tally.tries} tokens per try  #{(tally.tokens * 1000 / tally.generation_ms).round(1)} tokens/s"
  end
end

directory = ARGV[0]? || abort "usage: forced_json_benchmark MODEL_DIRECTORY [RUNS]"
runs = (ARGV[1]? || "20").to_i
bridge = Llamero::Native::MLXBridge.try_load || abort "MLX bridge not found; build it with native/llamero-mlx/build.sh"
runtime = Llamero::Native::MLXRuntime.new(model_id: File.basename(directory), model_path: directory, bridge: bridge)
session = runtime.start_session
session.load_model
puts "#{File.basename(directory)}, #{runs} runs per row, up to #{TRIES} tries each, temperature #{TEMPERATURE}"

compare(session, "invoice", runs, "Extract the invoice: Invoice INV-2048 for Hillside Bakery comes to 125.50 US dollars (USD) and has been paid.", BenchmarkInvoice) do |invoice|
  invoice.number == "INV-2048" && invoice.customer == "Hillside Bakery" && invoice.total_cents == 12550 && invoice.currency == "USD" && invoice.paid
end
compare(session, "contact", runs, "Extract the contact: Dana Reyes lives in Keene, NH. Email dana@example.com. Tags: septic, repeat.", BenchmarkContact) do |contact|
  contact.name == "Dana Reyes" && contact.email == "dana@example.com" && contact.address.city == "Keene" &&
    contact.address.state == "NH" && contact.tags == ["septic", "repeat"]
end
compare(session, "ticket", runs, "Extract the ticket titled \"Login page is down\". It is urgent and nobody is assigned. Ana spent 30 minutes on it and Lee spent 45.", BenchmarkTicket) do |ticket|
  ticket.title == "Login page is down" && ticket.priority.urgent? && ticket.assignee.nil? && ticket.minutes_by_person == {"Ana" => 30, "Lee" => 45}
end
compare(session, "code", runs, "Write a Crystal method `greeting(name : String) : String` that returns \"Hello, NAME!\" on one line and \"Welcome.\" on the next.", BenchmarkCode) do |answer|
  answer.code.includes?("def greeting(") && answer.code.includes?('\n') && !answer.code.includes?("```") && !answer.explanation.empty?
end
runtime.close
