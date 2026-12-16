# Guidance for coding agents

This file is for AI coding agents (Claude Code, Cursor, Codex, Copilot, ...) working in this repository. It follows [Fluentd's AGENTS.md](https://github.com/fluent/fluentd/blob/master/AGENTS.md) for the documentation, the DCO sign-off and keeping changes small, and adds what is specific to this plugin. Fluentd's RuboCop, pull request template and Discussions do not apply here.

## Primary sources

- This plugin: `README.md`. "Checks at startup" lists what the plugin warns about at startup and what the next major version will reject.
- Fluentd documentation: https://docs.fluentd.org/
  - Index for agents: https://docs.fluentd.org/llms.txt
  - Every page is also available as Markdown by appending `.md` to its URL, e.g. https://docs.fluentd.org/configuration/routing-examples.md
- Fluentd source, for how events are routed: `lib/fluent/event_router.rb`, `lib/fluent/root_agent.rb`, `lib/fluent/label.rb` and `lib/fluent/plugin_helper/event_emitter.rb` in https://github.com/fluent/fluentd. Check a claim about Fluentd there before you rely on it, at the tag of the latest release and at `v1.0.1`, the oldest Fluentd that the gemspec allows. If the behaviour changed in between, find the version where it changed.

## Repository layout

- `lib/fluent/plugin/out_rewrite_tag_filter.rb` – the whole plugin. It is an output plugin without a buffer, so `process` runs inside the caller's `emit`.
- `test/plugin/test_out_rewrite_tag_filter.rb` – all tests, written with test-unit and test-unit-rr.
- `example.conf`, `example2.conf` – sample configurations.

## Developing

- Install: `bundle install`
- Run all tests: `bundle exec rake test`
- Run one file: `bundle exec ruby -Ilib -Itest test/plugin/test_out_rewrite_tag_filter.rb`
- Run some tests: add `-n "/pattern/"`, which matches test names.
- Another Ruby in Docker: `docker run --rm -v "$PWD":/src -w /src ruby:3.2 sh -c 'bundle install && bundle exec rake test'`. Repeat for each Ruby you need.
- CI runs `bundle exec rake test` with CRuby 3.2 and later (from `ruby/actions`' version list, including `head`) on `ubuntu-latest`, `macOS-latest` and `windows-latest`. Assume your change must work on Windows.

## Compatibility

- The gemspec requires `fluentd >= 1.0.1, < 2` and declares no Ruby version. The README says Ruby 2.1 or later for this plugin 2.1.0 and later. Keep the lib working with both until a major version raises them.
- So the lib must parse and run on Ruby 2.1: do not use `&.`, `<<~`, `Hash#transform_values`, `String#match?`, numbered block parameters, pattern matching, or other later syntax and methods. CI does not test Ruby before 3.2, so check the syntax yourself: `docker run --rm -v "$PWD/lib:/src/lib:ro" ruby:2.1 ruby -c /src/lib/fluent/plugin/out_rewrite_tag_filter.rb`. This checks only the syntax; check each core method you add in the Ruby 2.1 documentation.
- This rule is for `lib/`. The tests already use later methods, such as `String#match?`, and are run only on the Ruby versions of CI.
- Use only Fluentd APIs that exist in 1.0.1, or handle the difference. For example, `label @ROOT` is the root router only since Fluentd 1.14.0; the plugin does not compare versions but calls `event_emitter_router` and treats `ArgumentError` as a label that is not defined.
- Do not read private internals of Fluentd, such as `@match_rules` of `EventRouter`. Use public methods, such as `Fluent::Engine.root_agent.find_label`, which raises `ArgumentError` for a label that is not defined.

## Behaviour that must not change

- A configuration that works on master keeps working and gives the same tags, labels and records.
  - Patch versions: bug fixes only. If a fix changes the output of a configuration that works, keep the change as small as the fix needs and write it in the README.
  - Minor versions: new warnings are fine. A configuration that starts must keep starting.
  - Major versions: stopping the startup, and requiring a newer Fluentd or Ruby.
- Before you change behaviour, list the configurations that work on master and that your change touches, and test them. Check at least: no `<label @ERROR>` (the error goes back to the input), `@label` on the `<match>` section, `workers` more than 1, a `<filter>` before the plugin, values and tags in ASCII-8BIT, and `LC_ALL=C`.
- One pull request has one purpose. Do not change what users see outside that purpose; put that in another pull request.
- Do not add work when an option is off. For new per-record work, time the same large input (for example, 10,000 records) before and after the change, with the option off and on, in both emit modes, and put the numbers in the pull request.
- An example in the README must work as written.

## Fluentd behaviours to know

- Errors: an exception raised in `process` is caught by `EventRouter#emit_stream` and passed to `RootAgent#handle_emits_error`. With `<label @ERROR>`, the event stream of the failing `emit_stream` call goes there (since Fluentd 1.15.0, the stream as the `<filter>` sections left it). The plugin emits per label and tag in batch mode and per record in record mode, so this is not always the whole stream that the input emitted. Without `<label @ERROR>`, Fluentd logs `emit transaction failed` and raises the error again, so it goes back through each nested `emit` to the input plugin (`in_http`, for example, answers 500 and the sender can retry). Each nested `emit_stream` logs the warning and the backtrace again; `emit_error_log_interval` in `<system>` thins these logs out.
- Prefer raising to rescuing. `router.emit_error_event` without `<label @ERROR>` only logs `dump an error event` and drops the record, so rescuing and calling it turns an error that went back to the input into a lost record. A broad `rescue => e` also hides bugs in the plugin. If you add a path that drops a record because of an error, log the record, not just a count. (Records that match no rule are dropped by design without a log at the default level.)
- `SystemStackError` is not a `StandardError`, so `emit_stream` does not catch it and it does not go to `@ERROR`.
- `label ""` and no `label` both emit through the plugin's `router`: the `@label` of the `<match>` section if it has one, otherwise the label that the `<match>` section is in, and the top level only when the `<match>` section is at the top level. Neither sends the event back to the top level from inside a `<label>`. They differ in one way: a rule without `label` does not re-emit an event whose tag is unchanged, but a rule with `label ""` does.
- Labels are set up in this order: every `<label>` except `@ERROR` is added, then each is configured, then `<label @ERROR>` is added and configured, then the top level. So `find_label("@ERROR")` fails while a `<match>` in another `<label>` is configured.
- `<label @ERROR>` routes to itself. An error raised inside it goes through `handle_emits_error` to `@ERROR` again, and a rule with `label @ERROR` inside it sends the event back to the same label. If the event keeps failing, or keeps coming back to the same rule, this loops until `SystemStackError`. To know whether the plugin is inside `@ERROR`, compare `context_router` with `Fluent::Engine.root_agent.find_label("@ERROR").event_router`. `out_copy` gives its own `context_router` to each `<store>`, and `<store ignore_error>` catches and logs a `StandardError` itself (not `SystemStackError`).
- With `workers` more than 1, a `<label>` inside `<worker N>` exists only in that worker, so a label that is not found at startup may be defined for another worker.
- Re-emission is synchronous and nests: each pass through this plugin adds frames to the stack of the input's thread. A loop of rules, or a loop through other `<match>` sections, ends in `SystemStackError`. The depth at which it happens depends on the OS, the Ruby version, the other plugins in the path, and whether the emit runs in a Fiber, whose VM stack is much smaller than a thread's (see `RubyVM::DEFAULT_PARAMS`). A depth that passes on Linux can fail on Windows: decide any limit from the results of the Windows CI too, and make it configurable, because a fixed limit also stops chains that would end.

## Ruby and encoding pitfalls

- `Regexp#fixed_encoding?` is also true for an ASCII-8BIT regexp. To know whether a pattern is UTF-8, check `regexp.encoding == Encoding::UTF_8`.
- Captures of an ASCII-8BIT value are ASCII-8BIT. Joining one that has non-ASCII bytes with non-ASCII UTF-8 text, such as `tag ログ.$1`, raises `Encoding::CompatibilityError`. A character can also be split between two captures, so a capture read as UTF-8 alone can be invalid while the joined tag is valid: check `valid_encoding?` on the joined tag, not on each capture. Build the tag as master does first, and change the encoding only when that fails. The README section "Values in ASCII-8BIT" describes the current behaviour.
- `String#==` is false for the same non-ASCII bytes in UTF-8 and in ASCII-8BIT.
- `Regexp#to_s` normalizes the source (`/x/i` and `/(?i:x)/` give the same string); `Regexp#eql?` does not.
- `String#capitalize` changes the first character, not the first letter (`"1ST"` becomes `"1st"`). Before Ruby 2.4 it changes only ASCII letters.
- `Hash#to_s` differs between Ruby versions (`{"a" => 1}` since Ruby 3.4).
- Output of backticks has `Encoding.default_external`. With `LC_ALL=C`, and no `-E` or other override, it is US-ASCII, and from Ruby 3.2 `strip` on non-ASCII output raises `Encoding::CompatibilityError`.

## Testing

- The test driver (`Fluent::Test::Driver::Output`) replaces `event_emitter_router` with one that accepts any label and records events without their label. It cannot show that a label is undefined, where an event went, or what Fluentd does with an error. For those, configure the plugin directly against `Fluent::Engine.root_agent`, as the "configure checks" tests do, or build a real configuration with `Fluent::Engine.run_configure` and collect the events with an output registered by `Fluent::Plugin.register_output`. `root_agent.add_label("@ERROR")` alone does not set up the error collector; `handle_emits_error` still raises. With `workers 2`, the collecting output needs `multi_workers_ready?` to return true.
- Assert the message, not only the class: `e = assert_raise(Fluent::ConfigError) { create_driver(conf) }` then `assert_match(/.../, e.message)`. For warnings, use the helpers `assert_warned` or `assert_broken` in the test file.
- Run behaviour tests in both `emit_mode batch` and `emit_mode record` (`EMIT_MODES`).
- Each `d.feed` is a separate event stream. To test what happens to the other records of the same stream, feed one `Fluent::MultiEventStream`.
- A new test must fail on the code before the fix. Check that before you push.

## Wording

- Call a `<match>` block in the configuration a "`<match>` section", as Fluentd's own messages do. Do not call it an "instance" in user-facing text.
- Make descriptions match the actual behaviour exactly, and keep the `desc` strings in sync with the README.
- Do not document things outside this plugin, such as Fluentd's signals; link to the Fluentd documentation.

## Issues and pull requests

- Commits need a DCO sign-off (`git commit -s`), as in Fluentd.
- Blank issues are disabled. Use `.github/ISSUE_TEMPLATE/bug_report.yaml` or `.github/ISSUE_TEMPLATE/feature_request.yaml` and keep their fields. Questions go to https://discuss.fluentd.org/.
- In a pull request, say what changes for users, which configurations you checked against master, and with which Fluentd and Ruby versions.

## Code Review Rules

### Report every finding

- Report all findings, not only P0 and P1. Also post P2 and P3 findings, such as a README, CHANGELOG or `desc` sentence that does not match the behaviour, a test name or comment that does not match the code, or a test that would pass without the fix. Give the priority of each finding.
