$:.push File.expand_path("../lib", __FILE__)

Gem::Specification.new do |s|
  s.name        = "fluent-plugin-rewrite-tag-filter"
  s.version     = "2.4.2"
  s.license     = "Apache-2.0"
  s.authors     = ["Kentaro Yoshida"]
  s.email       = ["y.ken.studio@gmail.com"]
  s.homepage    = "https://github.com/fluent/fluent-plugin-rewrite-tag-filter"
  s.summary     = %q{Fluentd Output filter plugin. It has designed to rewrite tag like mod_rewrite. Re-emmit a record with rewrited tag when a value matches/unmatches with the regular expression. Also you can change a tag from apache log by domain, status-code(ex. 500 error), user-agent, request-uri, regex-backreference and so on with regular expression.}

  # A source archive has no .git, and git can fail in a checkout (e.g. the
  # checkout is owned by another user, or git is not installed). List the
  # same files with patterns then.
  # A new file outside these patterns is packaged only from a git checkout;
  # add it here to package it from a source archive too.
  files = if File.exist?(File.join(__dir__, ".git"))
    begin
      listed = IO.popen(%w[git ls-files -z], chdir: __dir__, &:read).split("\0")
      listed if $?.success?
    rescue Errno::ENOENT
    end
  end
  files ||= Dir.glob(%w[
    .github/**/*.{yml,yaml} .gitignore Gemfile LICENSE.txt README.md Rakefile
    example.conf example2.conf fluent-plugin-rewrite-tag-filter.gemspec
    lib/**/*.rb test/**/*.rb
  ]).sort
  s.files         = files
  s.test_files    = files.grep(%r{\Atest/.*\.rb\z})
  s.require_paths = ["lib"]

  s.add_development_dependency "test-unit", ">= 3.1.0"
  s.add_development_dependency "test-unit-rr"
  s.add_development_dependency "rake"
  s.add_runtime_dependency "fluentd", ">= 1.0.1", "< 2"
  s.add_runtime_dependency "fluent-config-regexp-type"
end
