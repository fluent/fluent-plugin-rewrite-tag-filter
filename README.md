# fluent-plugin-rewrite-tag-filter

[![Testing on macOS](https://github.com/fluent/fluent-plugin-rewrite-tag-filter/actions/workflows/macos.yml/badge.svg)](https://github.com/fluent/fluent-plugin-rewrite-tag-filter/actions/workflows/macos.yml)
[![Testing on Ubuntu](https://github.com/fluent/fluent-plugin-rewrite-tag-filter/actions/workflows/linux.yml/badge.svg)](https://github.com/fluent/fluent-plugin-rewrite-tag-filter/actions/workflows/linux.yml)
[![Testing on Windows](https://github.com/fluent/fluent-plugin-rewrite-tag-filter/actions/workflows/windows.yml/badge.svg)](https://github.com/fluent/fluent-plugin-rewrite-tag-filter/actions/workflows/windows.yml)

## Overview

Rewrite Tag Filter for [Fluentd](http://fluentd.org). It is designed to rewrite tags like mod_rewrite.  
Re-emit the record with rewritten tag when a value matches/unmatches with a regular expression.  
Also you can change a tag from Apache log by domain, status code (ex. 500 error),  
user-agent, request-uri, regex-backreference and so on with regular expression.

This is an output plugin because fluentd's `filter` doesn't allow tag rewrite.

## Requirements

| fluent-plugin-rewrite-tag-filter | Fluentd     | Ruby   |
|----------------------------------|-------------|--------|
| >= 3.0.0                         | >= v1.14.0  | >= 2.4 |
| >= 2.1.0                         | >= v1.0.1   | >= 2.1 |
| 2.0.x                            | >= v0.14.20 | >= 2.1 |
| < 2.0.0                          | >= v0.12.0  | >= 1.9 |

## Installation

Install with `gem` or `td-agent-gem` command as:

```
# for system installed fluentd
$ gem install fluent-plugin-rewrite-tag-filter

# for td-agent2 (with fluentd v0.12)
$ sudo td-agent-gem install fluent-plugin-rewrite-tag-filter -v 1.6.0

# for td-agent3 (with fluentd v0.14)
$ sudo td-agent-gem install fluent-plugin-rewrite-tag-filter
```

For more details, see [Plugin Management](https://docs.fluentd.org/deployment/plugin-management)

## Configuration

* **rewriterule\<num\>** (string) (optional) \<attribute\> \<regex_pattern\> \<new_tag\>
  * Obsoleted: Use \<rule\> section
* **capitalize_regex_backreference** (bool) (optional): Convert the first character of every matched regex backreference to upper case and the rest to lower case, as Ruby's `String#capitalize` does. (ex: maps -> Maps, exampleMail -> Examplemail) for more details, see usage.
  * Default value: no
* **remove_tag_prefix** (string) (optional): Remove tag prefix for tag placeholder. (see the section of "Tag placeholder")
* **hostname_command** (string) (optional): Override hostname command for placeholder. (see the section of "Tag placeholder")
  * Default value: `hostname`
* **emit_mode** (enum) (required): Specify emit_mode to `batch` or `record`. `batch` will emit events per rewritten tag, and decrease IO. `record` will emit events per record.
  * Default value: `batch`

### \<rule\> section (optional) (multiple)

* **key** (string) (required): The field name to which the regular expression is applied.
  A value that is not a String is converted with Ruby's `to_s` before matching. For a Hash or an Array, the result can change with the Ruby version or the locale (for example, `{"a"=>1}` before Ruby 3.4 and `{"a" => 1}` since Ruby 3.4), so point `key` at the value inside it with a nested key instead (see "Nested attributes").
* **pattern** (regexp) (required): The regular expression.
  `/regexp/` is preferred because `/regexp/` style can support character classes such as `/[a-z]/`.
  The pattern without slashes will cause errors if you use patterns start with character classes.
* **tag** (string) (required): New tag. A backreference to a capture group that the pattern does not have, such as `$0` or `$3` for a pattern with two groups, expands to an empty string, and a warning is logged at startup (see "Checks at startup").
* **label** (string) (optional): New label. If specified, label can be changed per-rule.
  The label must be defined with `<label>` in the configuration (see "Checks at startup"). `label ""` needs no `<label>`, nor does `label @ROOT` on Fluentd 1.14.0 or later.
* **invert** (bool) (optional): If true, rewrite tag when unmatch pattern
  * Default value: `false`

### Usage

This example drops requests for some static file extensions (images, PDFs, and ZIP archives), non-200 responses, and virtual hosts that do not end with `.com`, then routes the remaining requests by virtual host. On Debian and Ubuntu, configure Apache to log the virtual host name (`%v`), final status (`%>s`), and URL path (`%U`) in a separate access log:

```apache
LogFormat "%v %t %>s %U" fluent_vhost
CustomLog "/var/log/apache2/vhost_access.log" fluent_vhost
```

On RHEL-family systems, use `/var/log/httpd/vhost_access_log` in both `CustomLog` and the `<source>` `path` below.

The user that runs Fluentd must be able to read this log. fluent-package runs Fluentd as `_fluentd` on Debian and Ubuntu and as `fluentd` on RHEL-family systems, and these users cannot read `/var/log/apache2` or `/var/log/httpd` by default. On Debian and Ubuntu, you can add `_fluentd` to the `adm` group and restart Fluentd. On RHEL-family systems, `/var/log/httpd` is open only to root, so `fluentd` needs access to that directory. See [the `in_tail` FAQ](https://docs.fluentd.org/input/tail#intail-shows-pathtofile-unreadable-log-message-why) for other ways, such as the `cap_dac_read_search` capability.

Debian and Ubuntu also have `other_vhosts_access.log`, but it only has the virtual hosts without their own log, and the default sites have their own `access.log`, so it is not used here.

`%v` logs the `ServerName` of the virtual host as written in the Apache config. A request for a `ServerAlias` name is logged with that `ServerName`, and a request for an unknown host is logged with the `ServerName` of the default virtual host. The patterns on `domain` are case-sensitive.

A virtual host that has its own `CustomLog` or `TransferLog` does not use the server-wide `CustomLog`, so its requests do not reach this log. Add the `CustomLog` line above inside such a `<VirtualHost>` as well, keeping its existing log.

On Apache 2.4.19 and later, you can write `GlobalLog` instead of `CustomLog` in the line above. Virtual hosts with their own logs also write to a `GlobalLog`, so then do not add the line inside any `<VirtualHost>`. Otherwise their requests are logged twice.

For example, `mail.example.com [10/Oct/2000:13:55:36 -0700] 200 /index` is routed to `site.ExampleMail`.

```
<source>
  @type tail
  path /var/log/apache2/vhost_access.log
  <parse>
    @type regexp
    expression /^(?<domain>\S+) \[(?<time>[^\]]+)\] (?<status>\d{3}) (?<path>.*)$/
    time_format %d/%b/%Y:%H:%M:%S %z
  </parse>
  tag td.apache.access
  pos_file /var/log/fluent/vhost_access.pos
</source>

# "capitalize_regex_backreference yes" converts the first character of every matched backreference to upper case and the rest to lower case. ex: maps -> Maps
# At 2nd <rule>, redirect to tag named "clear" which unmatched for status code 200.
# At 3rd <rule>, redirect to tag named "clear" which is not end with ".com"
# At 6th <rule>, "site.$2$1" to be "site.ExampleMail" by capitalize_regex_backreference option.
<match td.apache.access>
  @type rewrite_tag_filter
  capitalize_regex_backreference yes
  <rule>
    key     path
    pattern /\.(gif|jpe?g|png|pdf|zip)$/
    tag clear
  </rule>
  <rule>
    key     status
    pattern /^200$/
    tag     clear
    invert  true
  </rule>
  <rule>
    key     domain
    pattern /^.+\.com$/
    tag     clear
    invert  true
  </rule>
  <rule>
    key     domain
    pattern /^maps\.example\.com$/
    tag     site.ExampleMaps
  </rule>
  <rule>
    key     domain
    pattern /^news\.example\.com$/
    tag     site.ExampleNews
  </rule>
  <rule>
    key     domain
    pattern /^(mail)\.(example)\.com$/
    tag     site.$2$1
  </rule>
  # Note: Specify catch-all rule in the last block not to lose unmatched records.
  # This rule only covers records that actually have a non-empty "domain" field.
  # See "Handling records that do not have the key" below for a rule that covers every record.
  <rule>
    key     domain
    pattern /.+/
    tag     site.unmatched
  </rule>
</match>

<match site.*>
  @type mongo
  host localhost
  database apache_access
  remove_tag_prefix site
  tag_mapped
  capped
  capped_size 100m
</match>

<match clear>
  @type null
</match>
```

### Result

```
$ mongo
MongoDB shell version: 2.2.0
> use apache_access
switched to db apache_access
> show collections
ExampleMaps
ExampleNews
ExampleMail
unmatched
```

### Debug

On starting td-agent, Logging supported like below.

```
$ tailf /var/log/td-agent/td-agent.log
2012-09-16 18:10:51 +0900: adding match pattern="td.apache.access" type="rewrite_tag_filter"
2012-09-16 18:10:51 +0900: adding rewrite_tag_filter rule: [1, "path", /\.(gif|jpe?g|png|pdf|zip)$/, "clear"]
2012-09-16 18:10:51 +0900: adding rewrite_tag_filter rule: [2, "domain", /^maps\.example\.com$/, "site.ExampleMaps"]
2012-09-16 18:10:51 +0900: adding rewrite_tag_filter rule: [3, "domain", /^news\.example\.com$/, "site.ExampleNews"]
2012-09-16 18:10:51 +0900: adding rewrite_tag_filter rule: [4, "domain", /^(mail)\.(example)\.com$/, "site.$2$1"]
2012-09-16 18:10:51 +0900: adding rewrite_tag_filter rule: [5, "domain", /.+/, "site.unmatched"]
```

### Handling records that do not have the key

Each rule is evaluated against `record[key]`, and a record that matches none of the rules is not re-emitted, so it is silently dropped. A missing field is read as an empty string, and a normal rule (`invert false`) is skipped before its pattern is evaluated when the value is empty. Because of this, neither `pattern /.+/` nor `pattern /.*/` fires for a record that lacks the field, and a plain catch-all rule only covers records where the field exists and is not empty.

To catch every record regardless of whether the field exists, use an inverted rule whose pattern can never match anything, and place it as the last rule:

```
<rule>
  key     domain
  pattern /(?!)/
  invert  true
  tag     site.unmatched
</rule>
```

`(?!)` is an empty negative lookahead, so it never matches any input, and combined with `invert true` the rule always fires whether the field holds a value, is empty, or is absent from the record.

Note that this also means an inverted rule behaves differently from what you might expect for a missing field in general. For example, `pattern /^200$/` with `invert true` fires for a record that has no `status` field at all, because an empty string does not match that pattern.

If you want to keep unmatched records instead of discarding them, note that re-emitting them with the same tag into the same route is not possible. This is an output plugin, so the surrounding `<match>` has already routed the event here, and emitting it again with the same tag would make the same `<match>` catch it again forever. The plugin therefore skips an event whose tag is unchanged unless a `label` is given. To keep unmatched records, either rewrite them to a tag that the same `<match>` does not cover, or keep the tag and set `label` on the catch-all rule so that they are routed to another label:

```
<rule>
  key     domain
  pattern /(?!)/
  invert  true
  tag     ${tag}
  label   @UNMATCHED
</rule>
```

The `<label @UNMATCHED>` section must consume these records (for example, write them out). If it re-emits them with the tag unchanged and routes them back to `@UNMATCHED`, they loop for the same reason.

Alternatively, put `record_modifier` or `record_transformer` in front of this plugin so that the field always exists with a default value.

### Values in ASCII-8BIT

`in_tail` gives values in ASCII-8BIT when `encoding` is not set. Such a value is read as UTF-8 when the pattern is in UTF-8, such as a pattern with non-ASCII characters or `\p{Han}`, so the pattern can match it. The bytes that are not valid UTF-8 are replaced with `?`, as in a string with an invalid encoding, and the captures get the `?` too: `pattern /^(\S+) エラー/` with `tag t.$1` gives `t.caf?` for `"caf\xE9 エラー"`. A pattern in another encoding, such as a pattern with only ASCII characters, matches the bytes as before.

A capture from such a value is put into the tag as it is, as before. When a part in ASCII-8BIT cannot be joined with the rest of the tag, such as a capture for `tag ログ.$1`, or an ASCII-8BIT tag for `tag ${tag}.$1` with a capture in UTF-8, the parts in ASCII-8BIT are read as UTF-8 and the tag is built again. A character split between two captures is whole in the tag. If the tag is still not valid UTF-8 and the rule has captures, the tag is built as before, reading only the captures that are valid UTF-8 as UTF-8. If that fails too, the error is raised as before. With `capitalize_regex_backreference`, a capture that is valid UTF-8 is capitalized as UTF-8, as it is for a value in UTF-8. This changes the tags from before: `émile` becomes `Émile` instead of `émile`, and `aÉ` becomes `Aé` instead of `AÉ`. Before Ruby 2.4, `String#capitalize` changes only ASCII letters, also in UTF-8, so these tags do not change there. A capture that is not valid UTF-8, such as Latin-1 bytes, has only its ASCII letters changed, as before.

A tag can be in ASCII-8BIT too, when a rule puts a capture with non-ASCII bytes into it, such as `pattern /^(.+)$/` with `tag $1.app`. A later rewrite_tag_filter may remove a part of such a tag with `remove_tag_prefix` or `remove_tag_regexp` in UTF-8. Examples are `remove_tag_prefix ログ` and `remove_tag_regexp /^\p{Katakana}+\./`. Then the tag is read as UTF-8 to remove the part. The rest of the tag stays in ASCII-8BIT, as it does with a prefix with only ASCII characters. If the tag is not valid UTF-8, `Encoding::CompatibilityError` is raised as before. A `remove_tag_regexp` in another encoding matches the bytes as before. For example, `/^.{2}\./` removes `ログ.` from `ログ.app` in UTF-8, but nothing from the same tag in ASCII-8BIT.

This plugin treats a tag in ASCII-8BIT and a tag in UTF-8 with the same bytes, such as `app.あ`, as unchanged, so a rule without `label` drops the event, as for any unchanged tag. A regexp `<match>`, which Fluentd v1.11.2 and later support, can tell them apart. For example, `<match /^app\..$/>` matches `app.あ` in UTF-8, where `あ` is one character, but not in ASCII-8BIT, where it is three bytes. So an event whose tag is rewritten from `app.あ` in ASCII-8BIT to `app.あ` in UTF-8 is dropped, even when this `<match>` matches only the new tag. To keep it, set `label` in the `<rule>`, such as `label @OUT`, and put a `<match>` that writes out the event in `<label @OUT>`. Every event rewritten by this rule then goes to `@OUT`. Use a pattern that matches the new tag in both encodings, such as `<match app.**>`. In that label, a `<filter>` or `<match>` with non-ASCII characters, such as `<match app.あ>`, raises `Encoding::CompatibilityError` for a tag in ASCII-8BIT. If `@OUT` sends the event back to this rule, the event loops.

### Checks at startup

The rules are checked at startup. A setting that may not do what you meant is reported with a warning, and Fluentd keeps starting:

- A backreference to a capture group that the pattern does not have, such as `$0`, `$01`, or `$3` for a pattern with two groups. It expands to an empty string.
- A backreference in an invert rule. An invert rule has no captures, so it stays in the tag as written.
- Text that looks like a placeholder but is not one (see "Tag placeholder").
- An empty tag.

The following settings are certainly broken. They are reported with a warning for now, and the next major version will stop the startup with a configuration error:

- A label that is not defined with `<label>`. `label ""` needs no `<label>`, nor does `label @ROOT` on Fluentd 1.14.0 or later. The event stream that has a record for it raises the error, so Fluentd sends the whole stream to `@ERROR`, or the error goes back to the input without `<label @ERROR>`. When the plugin is in `<store ignore_error>` of `out_copy`, `out_copy` can catch the error before Fluentd routes it: it logs the error, and the stream does not go to `@ERROR`. `label @ERROR` is checked only at the top level, in a `<match>` or its `<store>` of `out_copy`, because `@ERROR` is set up after the other `<label>` sections. Define `<label @ERROR>` when a rule uses it. With `workers` more than 1, it is only warned, because a `<label>` in `<worker N>` is set up only in that worker. In `<worker N>`, the label must be defined for that worker.
- A range in `${tag_parts[n]}` or `__TAG_PARTS[n]__`, such as `${tag_parts[0..2]}`. A tag that has a range with one-digit numbers in both forms, such as `t.${tag_parts[0..1]}.__TAG_PARTS[0..1]__`, already stops the startup, as in the earlier versions.

### Metrics

The plugin counts what happens to each record. The counters are totals for each `<match>`, and `in_monitor_agent` shows them with the other statistics of the plugin, in `/api/plugins.json` and `/api/plugins`. They need Fluentd v1.14.0 or later.

| Name | Counted when |
|---|---|
| `reemitted_records` | A record is re-emitted with a new tag or label. A rule with `label @ERROR` counts here. |
| `dropped_unmatched_records` | No rule matches a record. |
| `dropped_unchanged_tag_records` | A rule matches, but the tag does not change and no label is set. |

A record is counted each time it passes through this plugin, so a re-emitted record that comes back to the same `<match>` is counted again. A record that a later plugin fails to handle is counted in `reemitted_records`. An error that this plugin raises, such as for a label that is not defined, is counted in `retry_count` of the output, which is `num_errors` of the output in the metrics. Without `<label @ERROR>`, an error that a later plugin raises when it gets the records comes back through this plugin, unless a plugin on the way catches it, and it is counted in the same way. Then the records of the event stream are not counted as dropped, because Fluentd sends the whole stream to `@ERROR` or back to the input. With `ignore_error` in `<store>` of `out_copy`, `out_copy` logs the error, and the stream does not go to `@ERROR` or back to the input, while the other `<store>`s still get it. Its records are not counted as dropped either. In both cases, the records that were already re-emitted before the error are counted in `reemitted_records`.

The counters have no breakdown by tag, because a tag made from a record can take any number of values. To count records by tag, count them where they arrive, for example with fluent-plugin-prometheus.

```
<source>
  @type monitor_agent
  bind 127.0.0.1
  port 24220
</source>
```

```
$ curl -s 'http://localhost:24220/api/plugins.json?type=rewrite_tag_filter'
```

### Nested attributes

Dot notation:

```
<match kubernetes.**>
  @type rewrite_tag_filter
  <rule>
    key $.kubernetes.namespace_name
    pattern ^(.+)$
    tag $1.${tag}
  </rule>
</match>
```

Bracket notation:

```
<match kubernetes.**>
  @type rewrite_tag_filter
  <rule>
    key $['kubernetes']['namespace_name']
    pattern ^(.+)$
    tag $1.${tag}
  </rule>
</match>
```

An element of an Array is read with its index, such as `$.items[0].type` or `$['items'][0]['type']`:

```
<match app.**>
  @type rewrite_tag_filter
  <rule>
    key $.items[0].type
    pattern ^(.+)$
    tag $1.${tag}
  </rule>
</match>
```

For `{"items": [{"type": "login"}, {"type": "logout"}]}` with the tag `app.log`, the key reads `login`, and the tag becomes `login.app.log`.

The dot notation and bracket notation examples above can process nested attributes like following:

```
{
  "kubernetes": {
    "namespace_name": "default"
  }
}
```

When original tag is `kubernetes.var.log`, this will be converted to `default.kubernetes.var.log`.

When a parent of the nested key cannot be read with the next key, such as `{"kubernetes": "text"}` or `{"kubernetes": ["x"]}` for the key above, the key is treated as missing (see "Handling records that do not have the key"), and a warning is logged once for each rule.

### Tag placeholder

It is supported these placeholder for new_tag (rewritten tag).

- `${tag}`
- `__TAG__`
- `${tag_parts[n]}`
- `__TAG_PARTS[n]__`
- `${hostname}`
- `__HOSTNAME__`

The placeholder of `${tag_parts[n]}` and `__TAG_PARTS[n]__` acts accessing the index which split the tag with "." (dot).  
For example with `td.apache.access` tag, it will get `td` by `${tag_parts[0]}` and `apache` by `${tag_parts[1]}`.

**Note** Currently, range expression ```${tag_parts[0..2]}``` is not supported. A warning is logged at startup when it is used, and the next major version will stop the startup (see "Checks at startup").

Placeholder names are case-sensitive. A warning is logged at startup when the tag has text that looks like a placeholder but is not one of the above: `${...}`, or `__TAG__`, `__HOSTNAME__` or `__TAG_PARTS[n]__` in another case. Other text between double underscores, such as `app__web__log`, is a plain tag. `${unknown}`, `__UNKNOWN__` and `${tag_parts[01]}` expand to an empty string, and `${TAG}`, `__tag__` and `${tag_parts[-1]}` stay in the tag as written.

#### Placeholder Options

* `remove_tag_prefix`  

This option adds removing tag prefix for `${tag}` or `__TAG__` in placeholder.

* `remove_tag_regexp`  

This option adds removing tag regexp for `${tag}` or `__TAG__` in placeholder.

* `hostname_command` 

By default, execute command as `hostname` to get full hostname.  
On your needs, it could override hostname command using `hostname_command` option.  
It comes short hostname with `hostname_command hostname -s` configuration specified.

The command runs when the plugin is configured, and only when a rule uses `${hostname}` or `__HOSTNAME__`.

To pick up a new hostname, reload the configuration, for example with `systemctl reload fluentd` or `SIGHUP` to the supervisor. See [Signals](https://docs.fluentd.org/deployment/signals) for details.

#### Placeholder Usage

It's a sample to rewrite a tag with placeholder.

```
# It will get "rewritten.access.ExampleMail"
<match apache.access>
  @type rewrite_tag_filter
  capitalize_regex_backreference yes
  remove_tag_prefix apache
  <rule>
    key     domain
    pattern ^(mail)\.(example)\.com$
    tag     rewritten.${tag}.$2$1
  </rule>
</match>

# It will get "rewritten.access.ExampleMail"
<match apache.access>
  @type rewrite_tag_filter
  capitalize_regex_backreference yes
  remove_tag_regexp /^apache\./
  <rule>
    key     domain
    pattern ^(mail)\.(example)\.com$
    tag     rewritten.${tag}.$2$1
  </rule>
</match>

# It will get "http.access.log"
<match input.{apache,nginx}.access.log>
  @type rewrite_tag_filter
  remove_tag_regexp /^input\.(apache|nginx)\./
  <rule>
    key     domain
    pattern ^.+$
    tag     http.${tag}
  </rule>
</match>

# It will get "rewritten.ExampleMail.app30-124.foo.com" when hostname is "app30-124.foo.com"
<match apache.access>
  @type rewrite_tag_filter
  capitalize_regex_backreference yes
  <rule>
    key     domain
    pattern ^(mail)\.(example)\.com$
    tag     rewritten.$2$1.${hostname}
  </rule>
</match>

# It will get "rewritten.ExampleMail.app30-124" when hostname is "app30-124.foo.com"
<match apache.access>
  @type rewrite_tag_filter
  capitalize_regex_backreference yes
  hostname_command hostname -s
  <rule>
    key     domain
    pattern ^(mail)\.(example)\.com$
    tag     rewritten.$2$1.${hostname}
  </rule>
</match>

# It will get "rewritten.game.pool"
<match app.game.pool.activity>
  @type rewrite_tag_filter
  <rule>
    key     domain
    pattern ^.+$
    tag     rewritten.${tag_parts[1]}.${tag_parts[2]}
  </rule>
</match>
```

### Altering Labels

In addition to changing tags, you can also change event's route by setting
 the label for the re-emitted event.

For example, given this configuration:

```
<match apache.access>
  @type rewrite_tag_filter
  <rule>
    key     domain
    pattern ^www\.example\.com$
    tag     web.${tag}
  </rule>
  <rule>
    key     domain
    pattern ^(.*)\.example\.com$
    tag     other.$1
    label   @other
  </rule>
</match>

<match web.apache.access>
  @type stdout
</match>

<label @other>
  <match other.**>
    @type stdout
  </match>
</label>
```

message: `{"domain": "www.example.com"}` will get its tag changed to 
`web.apache.access`, which the second `<match>` catches, while message 
`{"domain": "api.example.com"}` will get its tag changed to `other.api` and
 be sent to label `@other`, which must be defined with `<label>`.

## Example

- Example1: how to analyze response_time, response_code and user_agent for each virtual domain websites.  
https://github.com/y-ken/fluent-plugin-rewrite-tag-filter/blob/master/example.conf

- Example2: how to exclude specified patterns before analyze response_time for each virtual domain websites.  
https://github.com/y-ken/fluent-plugin-rewrite-tag-filter/blob/master/example2.conf

## Related Articles

- 自在にタグを書き換える fluent-plugin-rewrite-tag-filter でログ解析が捗るお話 #fluentd<br>
http://d.hatena.ne.jp/yoshi-ken/20120701/1341137269

- Fluentd & TreasureDataで こっそり始めるログ集計 Fluentd Meetup #2 @mikeda<br>
http://www.slideshare.net/baguzy/fluentd-meetup-2-14073930

- 似てる #fluentd プラグインの比較<br>
http://matsumana.wordpress.com/2012/11/15/%E4%BC%BC%E3%81%A6%E3%82%8B-fluentd-%E3%83%97%E3%83%A9%E3%82%B0%E3%82%A4%E3%83%B3%E3%81%AE%E6%AF%94%E8%BC%83/

- Fluentdの集約サーバ用設定ファイル (fluent-plugin-rewrite-tag-filter版)<br>
https://gist.github.com/matsumana/4078096

- 稼働中のFluentdにflowcounter pluginを導入してみた<br>
http://dayafterneet.blogspot.jp/2012/12/fluentdflowcounter-plugin.html

- fluent-plugin-rewrite-tag-filter v1.2.0 をリリースしました。新機能であるremove_tag_prefix設定の使い方を解説します。 #fluentd<br>
http://y-ken.hatenablog.com/entry/fluent-plugin-rewrite-tag-filter-v1.2.0

- fluent-plugin-rewrite-tag-filter v1.2.1 をリリースしました。設定サンプルと共にプレースホルダ機能強化内容を紹介します。 #fluentd<br>
http://y-ken.hatenablog.com/entry/fluent-plugin-rewrite-tag-filter-v1.2.1

- 待望の正規表現の否定パターンに対応した fluent-plugin-rewrite-tag-filter v1.3.0 をリリースしました #fluentd<br>
http://y-ken.hatenablog.com/entry/fluent-plugin-rewrite-tag-filter-v1.3.0

- 不具合修正版 fluent-plugin-rewrite-tag-filter v1.3.1 をリリースしました #fluentd<br>
http://y-ken.hatenablog.com/entry/fluent-plugin-rewrite-tag-filter-v1.3.1

- PostgreSQLのログをfluentdで回収する設定 — still deeper<br>
http://chopl.in/blog/2013/06/07/postgresql_csv_log_with_fluentd.html

- S3とFluentdを用いた効率的なログ管理 | SmartNews開発者ブログ<br>
https://developer.smartnews.com/blog/2013/09/02/an-effective-log-management-technique-which-uses-fluentd-and-s3/

- fluentd(td-agent) の導入 : Raccoon Tech Blog [株式会社ラクーン 技術戦略部ブログ]<br>
http://techblog.raccoon.ne.jp/archives/35031163.html

- fluent-plugin-rewrite-tag-filter v1.4.1 をリリースしました #fluentd<br>
http://y-ken.hatenablog.com/entry/fluent-plugin-rewrite-tag-filter-v1.4.1

## TODO

Pull requests are very welcome!!

## Copyright

Copyright :  Copyright (c) 2012- Kentaro Yoshida (@yoshi_ken)  
License   :  Apache License, Version 2.0

