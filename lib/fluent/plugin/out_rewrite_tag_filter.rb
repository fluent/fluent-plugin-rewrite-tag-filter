require "fluent/plugin/output"
require "fluent/config/regexp_type"

class Fluent::Plugin::RewriteTagFilterOutput < Fluent::Plugin::Output
  Fluent::Plugin.register_output('rewrite_tag_filter', self)

  helpers :event_emitter, :record_accessor

  desc "Convert the first character of every matched regex backreference to upper case and the rest to lower case, as Ruby's String#capitalize does."
  config_param :capitalize_regex_backreference, :bool, :default => false
  desc 'Remove tag prefix for tag placeholder.'
  config_param :remove_tag_prefix, :string, :default => nil
  desc "Remove tag regexp for tag placeholder."
  config_param :remove_tag_regexp, :regexp, default: nil
  desc 'Override hostname command for placeholder.'
  config_param :hostname_command, :string, :default => 'hostname'
  desc "The emit mode. If `batch`, this plugin will emit events per rewritten tag."
  config_param :emit_mode, :enum, list: [:record, :batch], default: :batch

  config_section :rule, param_name: :rules, multi: true do
    desc "The field name to which the regular expression is applied. A value that is not a String is converted with Ruby's to_s before matching."
    config_param :key, :string
    desc "The regular expression"
    config_param :pattern, :regexp
    desc "New tag"
    config_param :tag, :string
    desc "New label. If specified, label can be changed per-rule."
    config_param :label, :string, default: nil
    desc "If true, rewrite tag when unmatch pattern"
    config_param :invert, :bool, default: false
  end

  MATCH_OPERATOR_EXCLUDE = '!'

  # Backreferences and placeholders, tokenized the same way as expand_tag.
  TAG_TOKEN_REGEXP = /(\$\d+)|(\${[a-z_]+(?:\[[0-9]+\])?}|__TAG_PARTS\[[0-9]+\]__|__[A-Z_]+?__)/
  KNOWN_PLACEHOLDER_REGEXP = /\A(?:\${tag}|__TAG__|\${hostname}|__HOSTNAME__|\${tag_parts\[(?:0|[1-9][0-9]*)\]}|__TAG_PARTS\[(?:0|[1-9][0-9]*)\]__)\z/
  # Text that looks like a placeholder but is not tokenized, so it stays in the tag as written: ${...}, or a placeholder
  # name between double underscores in another case. Other text between double underscores is a plain tag.
  PLACEHOLDER_LIKE_REGEXP = /\${[^}\0]*}|__(?:tag|hostname|tag_parts\[[^\]\0]*\])__/i
  TAG_PARTS_RANGE_REGEXP = /\${tag_parts\[[0-9]+\.\.\.?[0-9]+\]}|__TAG_PARTS\[[0-9]+\.\.\.?[0-9]+\]__/
  UNCHANGED_TAG_TEMPLATES = ['${tag}', '__TAG__'].freeze

  def configure(conf)
    super

    # check_rule reads @remove_tag_regexp.
    if @remove_tag_prefix && @remove_tag_regexp
      raise Fluent::ConfigError, "remove_tag_prefix and remove_tag_regexp are exclusive"
    end

    unless @remove_tag_prefix.nil?
      @remove_tag_regexp = /^#{Regexp.escape(@remove_tag_prefix)}\.?/
    end

    @rewriterules = []
    rewriterule_names = []
    @rule_keys = {}
    @unreadable_key_warned = {}
    # The command does not run when no rule uses the hostname, so a missing command does not stop the startup.
    uses_hostname = @rules.any? { |rule| rule.tag.include?('${hostname}') || rule.tag.include?('__HOSTNAME__') }
    @hostname = uses_hostname ? `#{@hostname_command}`.chomp : ''

    # Only a plugin in <match> knows the pattern that routed events here. A plugin in <store> of out_copy does not.
    # <match> without a pattern is the same as <match **>.
    match_pattern = (conf.arg.empty? ? '**' : conf.arg) if conf.name == 'match'

    @rules.each do |rule|
      check_rule(rule, rule.label)
      check_loop(rule, rule.label, match_pattern) if match_pattern

      invert = rule.invert ? MATCH_OPERATOR_EXCLUDE : ""
      @rewriterules.push([record_accessor_create(rule.key), rule.pattern, invert, rule.tag, rule.label])
      @rule_keys[@rewriterules.last.first] = rule.key
      rewriterule_names.push([rule.key, invert, rule.pattern.to_s])
      log.info "adding rewrite_tag_filter rule: #{rule.key} #{@rewriterules.last}"
    end

    if conf.keys.any? {|k| k.start_with?("rewriterule") }
      raise Fluent::ConfigError, "\"rewriterule<num>\" support has been dropped. Use <rule> section instead."
    end

    unless @rewriterules.length > 0
      raise Fluent::ConfigError, "missing rewriterules"
    end

    unless @rewriterules.length == rewriterule_names.uniq.length
      raise Fluent::ConfigError, "duplicated rewriterules found #{@rewriterules.inspect}"
    end

    @batch_mode = @emit_mode == :batch
  end

  def multi_workers_ready?
    true
  end

  def get_router(tgt_label)
    label_router = if tgt_label.nil? || tgt_label.empty?
        router
    else
        event_emitter_router(tgt_label)
    end
    #log.trace "Got router for #{tgt_label}: #{!label_router.nil?}"
    return label_router
  end

  def process(tag, es)
    placeholder = get_placeholder(tag)
    new_event_streams =  Hash.new {|hh, kk| hh[kk] = Hash.new {|h, k| h[k] = Fluent::MultiEventStream.new }}if @batch_mode

    es.each do |time, record|
      rewrited_tag, rewrited_label  = rewrite_tag(tag, record, placeholder)
      if (rewrited_tag.nil? || same_tag?(tag, rewrited_tag)) && rewrited_label.nil?
        log.trace("rewrite_tag_filter: tag has not been rewritten", record)
        next
      end
      if new_event_streams.nil?
        get_router(rewrited_label).emit(rewrited_tag, time, record)
      else
        new_event_streams[rewrited_label][rewrited_tag].add(time, record)
      end
    end
    if !new_event_streams.nil?
      new_event_streams.each do |rewrited_label, label_event_streams |
        labeled_router = get_router(rewrited_label)
        label_event_streams.each do |rewrited_tag, new_es|
            labeled_router.emit_stream(rewrited_tag, new_es)
        end
      end
    end
  end

  # A tag built from an ASCII-8BIT capture is ASCII-8BIT, and String#== is false for the same non-ASCII bytes in UTF-8 and
  # ASCII-8BIT, so compare the bytes for these two encodings. In other encodings the same bytes can be different text.
  def same_tag?(tag, rewrited_tag)
    return true if tag == rewrited_tag
    return false unless (tag.encoding == Encoding::UTF_8 && rewrited_tag.encoding == Encoding::ASCII_8BIT) ||
                        (tag.encoding == Encoding::ASCII_8BIT && rewrited_tag.encoding == Encoding::UTF_8)
    tag.b == rewrited_tag.b
  end

  def rewrite_tag(tag, record, placeholder)
    @rewriterules.each do |record_accessor, regexp, match_operator, rewritetag, rewritelabel|
      rewritevalue = read_value(record_accessor, record)
      next if rewritevalue.empty? && match_operator != MATCH_OPERATOR_EXCLUDE
      last_match = regexp_last_match(regexp, rewritevalue)
      backreference_table = nil
      case match_operator
      when MATCH_OPERATOR_EXCLUDE
        next if last_match
      else
        next if !last_match
        backreference_table = get_backreference_table(last_match.captures)
      end
      return expand_tag(rewritetag, backreference_table, placeholder, tag), rewritelabel
    end
    return nil, nil
  end

  # The tag is built from the captures as they are, as before. When an ASCII-8BIT capture cannot be joined with the rest
  # of the tag, such as for `tag ログ.$1`, the captures that are valid UTF-8 are read as UTF-8 and the tag is built again.
  def expand_tag(rewritetag, backreference_table, placeholder, tag)
    unknown = []
    begin
      expand_tag_once(rewritetag, backreference_table, placeholder, unknown)
    rescue Encoding::CompatibilityError
      raise unless backreference_table
      unknown.clear
      # Not Hash#transform_values, which needs Ruby 2.4: Fluentd up to 1.8 runs on Ruby 2.1.
      utf8_table = backreference_table.map { |key, value| [key, binary_as_utf8(value)] }.to_h
      expand_tag_once(rewritetag, utf8_table, placeholder, unknown)
    end
  ensure
    # Warned after the last pass, so it is warned once even when the tag is built again, and also when building the tag
    # fails, as before.
    unknown.each do |name|
      log.warn "rewrite_tag_filter: unknown placeholder found. :placeholder=>#{name} :tag=>#{tag} :rewritetag=>#{rewritetag}"
    end
  end

  def expand_tag_once(rewritetag, backreference_table, placeholder, unknown)
    # Backreferences and placeholders are expanded in one pass, so text taken
    # from a record can never turn into a placeholder.
    rewritetag.gsub(TAG_TOKEN_REGEXP) do
      if $1
        # An invert rule has no captures, so "$1" stays as it is written.
        backreference_table ? backreference_table[$1] : $1
      else
        unknown << $2 unless placeholder.include?($2)
        placeholder[$2]
      end
    end
  end

  def read_value(record_accessor, record)
    value = begin
      record_accessor.call(record)
    rescue TypeError => e
      # A nested key whose parent cannot be read with the next key, such as $.log.level for {"log": "text"} or
      # {"log": ["x"]}, is treated as a missing key. A top-level key does not raise TypeError for a plain Hash.
      # Other errors, such as a top-level key for a record that is not a Hash, are raised as before.
      raise unless record.is_a?(Hash)
      warn_unreadable_key(record_accessor, e)
      nil
    end
    value.to_s
  end

  # Logged once for each rule, so that the log is not flooded. Two threads may both log it, which is harmless.
  def warn_unreadable_key(record_accessor, error)
    return if @unreadable_key_warned[record_accessor]
    @unreadable_key_warned[record_accessor] = true
    log.warn "rewrite_tag_filter: a parent in the nested key cannot be read with the next key, so the key is treated as missing. This is logged once for each rule", key: @rule_keys[record_accessor], error: error.message
  end

  # in_tail without `encoding` gives ASCII-8BIT strings.
  def binary_with_non_ascii?(value)
    value.is_a?(String) && value.encoding == Encoding::ASCII_8BIT && !value.ascii_only?
  end

  def binary_as_utf8(value)
    return value unless binary_with_non_ascii?(value)
    utf8 = value.dup.force_encoding(Encoding::UTF_8)
    utf8.valid_encoding? ? utf8 : value
  end

  # capitalize changes only the ASCII letters of an ASCII-8BIT capture, so "émile" stays "émile". Capitalize a capture
  # that is valid UTF-8 as UTF-8, and keep it in ASCII-8BIT, so the tag is built from the same encoding as before.
  def capitalize_capture(value)
    utf8 = binary_as_utf8(value)
    return value.capitalize if utf8.equal?(value)
    utf8.capitalize.force_encoding(Encoding::ASCII_8BIT)
  end

  def regexp_last_match(regexp, rewritevalue)
    # A pattern in UTF-8, such as one with non-ASCII characters or \p{Han}, cannot be matched against an ASCII-8BIT
    # string with non-ASCII bytes. Read the string as UTF-8, and the bytes that are not valid UTF-8 are replaced below.
    # A pattern in another encoding, such as one with only ASCII characters, matches the bytes as before.
    if regexp.encoding == Encoding::UTF_8 && binary_with_non_ascii?(rewritevalue)
      rewritevalue = rewritevalue.dup.force_encoding(Encoding::UTF_8)
    end
    if rewritevalue.valid_encoding?
      regexp.match(rewritevalue)
    else
      regexp.match(rewritevalue.scrub('?'))
    end
  end

  def get_backreference_table(elements)
    hash_table = Hash.new
    elements.each.with_index(1) do |value, index|
      # An optional group that did not participate in the match is nil.
      value = value.to_s
      hash_table["$#{index}"] = @capitalize_regex_backreference ? capitalize_capture(value) : value
    end
    return hash_table
  end

  def get_placeholder(tag)
    tag = tag.sub(@remove_tag_regexp, '') if @remove_tag_regexp

    result = {
      '__HOSTNAME__' => @hostname,
      '${hostname}' => @hostname,
      '__TAG__' => tag,
      '${tag}' => tag,
    }

    tag.split('.').each_with_index do |t, idx|
      result.store("${tag_parts[#{idx}]}", t)
      result.store("__TAG_PARTS[#{idx}]__", t)
    end

    return result
  end

  # Settings that are certainly broken are reported with report_broken_setting.
  # Settings that may not do what the user meant are reported with a warning.
  def check_rule(rule, label)
    # Before the warnings were added, a wrong condition stopped the startup only when a range was used in both forms
    # with one-digit numbers. Such a config has never started, so keep stopping it.
    if rule.tag =~ /\$\{tag_parts\[\d\.\.\.?\d\]\}/ && rule.tag =~ /__TAG_PARTS\[\d\.\.\.?\d\]__/
      raise Fluent::ConfigError, "${tag_parts[n]} and __TAG_PARTS[n]__ placeholder does not support range specify at #{rule}"
    end
    # The tokens are replaced with a character that cannot be in a placeholder, so the text around them does not join
    # into a new one, and text that a token takes is not checked as a range.
    masked_tag = rule.tag.gsub(TAG_TOKEN_REGEXP, "\0")
    if masked_tag =~ TAG_PARTS_RANGE_REGEXP
      report_broken_setting "${tag_parts[n]} and __TAG_PARTS[n]__ placeholder does not support range specify", key: rule.key, tag: rule.tag
    end

    # @ERROR is set up after the other <label> sections are configured and before the top level, so it can be looked up
    # only from the top level.
    if label && !label.empty? && label != '@ROOT' && (label != Fluent::RootAgent::ERROR_LABEL || top_level?)
      begin
        event_emitter_router(label)
      rescue ArgumentError
        message = "label #{label} is not defined. Define <label #{label}> or fix the label of the rule"
        if system_config.workers > 1
          # A <label> in <worker N> is set up only in that worker, and the rule may get no records in the other workers.
          log.warn "rewrite_tag_filter: #{message}. It may be defined in <worker> for another worker", key: rule.key, tag: rule.tag
        else
          report_broken_setting message, key: rule.key, tag: rule.tag
        end
      end
    end

    # An event with the unchanged tag is skipped when the rule has no label, but re-emitted when it has one, even
    # label "", which sends it to the router of this plugin.
    if label && unchanged_tag?(rule) && @remove_tag_regexp.nil? && comes_back?(label)
      message = "the rule re-emits events with the unchanged tag to label #{label.empty? ? '""' : label}, which routes them back to this plugin"
      if filtered_before?
        log.warn "rewrite_tag_filter: #{message}. They come back until a <filter> changes them so that another rule matches, or until SystemStackError is raised", key: rule.key, tag: rule.tag
      else
        report_broken_setting message, key: rule.key, tag: rule.tag
      end
    end

    if rule.tag.empty?
      log.warn "rewrite_tag_filter: the rule rewrites the tag to an empty string", key: rule.key
    end

    group_count = capture_group_count(rule.pattern)
    rule.tag.scan(TAG_TOKEN_REGEXP) do |backreference, placeholder|
      if backreference
        digits = backreference[1..-1]
        if rule.invert
          log.warn "rewrite_tag_filter: an invert rule has no captures, so #{backreference} stays in the tag as written", key: rule.key, tag: rule.tag
        elsif digits.start_with?('0')
          log.warn "rewrite_tag_filter: #{backreference} is not a backreference to a capture group, so it expands to an empty string. Backreferences start from $1 without a leading zero", key: rule.key, tag: rule.tag
        elsif group_count && digits.to_i > group_count
          log.warn "rewrite_tag_filter: the pattern has #{group_count} capture group(s), so #{backreference} expands to an empty string", key: rule.key, pattern: rule.pattern, tag: rule.tag
        end
      elsif placeholder !~ KNOWN_PLACEHOLDER_REGEXP
        log.warn "rewrite_tag_filter: unknown placeholder #{placeholder} expands to an empty string", key: rule.key, tag: rule.tag
      end
    end
    # A range is reported above, so it is not reported again here.
    masked_tag.gsub(TAG_PARTS_RANGE_REGEXP, "\0").scan(PLACEHOLDER_LIKE_REGEXP) do |text|
      log.warn "rewrite_tag_filter: #{text} is not a supported placeholder and stays in the tag as written", key: rule.key, tag: rule.tag
    end
  end

  # Fluentd strips the spaces around a value that is not quoted. A quoted tag with spaces changes the tag.
  def unchanged_tag?(rule)
    UNCHANGED_TAG_TEMPLATES.include?(rule.tag)
  end

  # Appending an empty alternative makes the pattern match an empty string, so the captures can be counted without
  # a sample. The newline ends a comment in the extended mode.
  def capture_group_count(pattern)
    match = Regexp.new("(?:#{pattern.source}\n)|", pattern.options).match("")
    match.nil? ? nil : match.captures.size
  rescue RegexpError
    nil
  end

  def top_level?
    root = Fluent::Engine.root_agent
    !context_router.nil? && !root.nil? && context_router.equal?(root.event_router)
  end

  # The router of the routing that this <match> is in. It is nil when the plugin is configured without Fluentd running,
  # as in a test that does not call Fluent::Test.setup.
  def own_router
    return context_router unless context_router.nil?
    root = Fluent::Engine.root_agent
    root.nil? ? nil : root.event_router
  end

  # Whether events re-emitted to the label go to the routing that this <match> is in.
  def comes_back?(label)
    own = own_router
    # Not get_router: EventEmitter#router sets the caller of the shared router.
    target = label.nil? || label.empty? ? @router : event_emitter_router(label)
    !own.nil? && target.equal?(own)
  rescue ArgumentError
    # The label is not defined, or it is @ERROR that is not set up yet.
    false
  end

  # Fluentd routes an event to the first <match> that covers its tag. The router knows only the sections before this
  # <match> here. A <filter> does not stop the routing, so it is not counted.
  # The routing rules added before this plugin, or nil when they cannot be read. They are not public, so if a Fluentd
  # version keeps them elsewhere or in another form, the callers do not report a working config as broken.
  # EventRouter#match cannot be used here: it caches the result before the later sections are added.
  def rules_before
    rules = own_router.instance_variable_get(:@match_rules)
    rules if rules.is_a?(Array) && rules.all? { |r| r.respond_to?(:match?) && r.respond_to?(:collector) }
  end

  def caught_before?(tag)
    rules = rules_before
    rules.nil? || rules.any? { |r| r.match?(tag) && !r.collector.is_a?(Fluent::Plugin::Filter) }
  end

  # A <filter> before this plugin may change the records, so that another rule matches them when they come back.
  # Without a tag, any <filter> counts: the tag of the incoming events is not known. When the rules cannot be read, a
  # <filter> may be there, so a working config is not reported as broken.
  def filtered_before?(tag = nil)
    rules = rules_before
    rules.nil? || rules.any? { |r| r.collector.is_a?(Fluent::Plugin::Filter) && (tag.nil? || r.match?(tag)) }
  end

  # A re-emitted event whose tag routes back to this <match> hits the same rule again, because the record is unchanged.
  # A tag that depends on neither the record nor the incoming tag is then rewritten to the same tag again,
  # so it is a broken setting. Otherwise check one sample and warn.
  def check_loop(rule, label, match_pattern)
    return unless comes_back?(label)
    # Without remove_tag_prefix and remove_tag_regexp, ${tag} keeps the tag. Such an event is skipped without label,
    # and reported by check_rule with label. With them, ${tag} is checked below like the other placeholders.
    return if unchanged_tag?(rule) && @remove_tag_regexp.nil?

    tokens = rule.tag.scan(TAG_TOKEN_REGEXP)
    variable = tokens.any? { |backreference, placeholder| backreference ? !rule.invert : placeholder =~ KNOWN_PLACEHOLDER_REGEXP && placeholder =~ /\A(?:\${tag|__TAG)/ }
    sample_tag = ''
    if variable
      # A sample incoming tag made from the first glob pattern. A regexp pattern gives no sample.
      sample_tag = match_pattern.split(/\s+/).find { |pattern| !pattern.start_with?('/') }
      return if sample_tag.nil?
      sample_tag = sample_tag.gsub(/\*\*?/, 'x').gsub(/\{([^,}]*)[^}]*\}/, '\\1')
    end
    placeholder = get_placeholder(sample_tag)
    new_tag = rule.tag.gsub(TAG_TOKEN_REGEXP) { $1 ? (rule.invert ? $1 : 'x') : placeholder[$2].to_s }

    return if caught_before?(new_tag) || !Fluent::EventRouter::Rule.new(match_pattern, nil).match?(new_tag)

    # A <filter> before this <match> for the new tag may change the records, so that another rule matches them when they
    # come back. A fixed tag is not certainly broken then.
    if variable || filtered_before?(new_tag)
      log.warn "rewrite_tag_filter: a re-emitted event may come back to this <match>, and be dropped, or come back again and again until SystemStackError is raised. Use a tag that this <match> does not cover, or a label that does not route back to it", key: rule.key, tag: rule.tag, example: new_tag
    elsif label.nil?
      # Without a label, the events are only dropped. A rule may be meant for it: an event whose tag is already the new tag
      # is not re-emitted, as the README says, so it is only warned.
      log.warn "rewrite_tag_filter: the events for the rule are dropped: tag #{new_tag} comes back to this <match>, and an event whose tag is already #{new_tag} is not re-emitted. Use a tag that this <match> does not cover, or a label that does not route back to it", key: rule.key, tag: rule.tag
    else
      report_broken_setting "the rule re-emits events with tag #{new_tag}, which comes back to this <match> and is re-emitted again and again until SystemStackError is raised. Use a tag that this <match> does not cover, or a label that does not route back to it", key: rule.key, tag: rule.tag
    end
  end

  # A config that has kept Fluentd running must not stop the startup after a minor update,
  # so a certainly broken setting is only warned for now. The next major version will raise Fluent::ConfigError here.
  # fields are logged after the message, like the other warnings.
  def report_broken_setting(message, **fields)
    log.warn "rewrite_tag_filter: #{message}. The next major version will stop the startup with this setting", fields
  end
end
