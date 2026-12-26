# frozen_string_literal: true

require_relative 'lib/citri/dashboard/version'

# Hard gate: never ship a dashboard-less gem. /monitor serves index.html, so a
# build tree without it produces a release where the dashboard is a 404.
build_index = 'lib/citri/dashboard/build/index.html'
unless File.file?(build_index)
  raise "gem build aborted: #{build_index} is missing — build the dashboard first " \
        '(cd frontend && npm ci && npm run build, then copy frontend/build/. to lib/citri/dashboard/build/)'
end

Gem::Specification.new do |spec|
  spec.name = 'citri-server'
  spec.version = Citri::Dashboard::VERSION
  spec.summary = 'Unified Citri entry point: control daemon, metrics router and monitoring dashboard'
  spec.description = 'The citri entry gem: a control daemon, a Rack middleware that observes a Citri engine (citri >= 0.1.4) and serves /metrics JSON, an SSE stream, and a static monitoring dashboard.'
  spec.license = 'MIT'
  spec.author = 'citri-server contributors'
  spec.required_ruby_version = '>= 3.2'
  spec.files = Dir['lib/**/*', 'exe/*', 'LICENSE', 'README.md', 'CHANGELOG.md'].select { |f| File.file?(f) }
  spec.bindir = 'exe'
  spec.executables = ['citri-control']
  spec.add_dependency 'rack', '~> 3.0'
  spec.add_dependency 'rackup'
  spec.add_dependency 'webrick'
  spec.add_development_dependency 'minitest', '5.25.5'
  spec.add_development_dependency 'rake'
  spec.add_development_dependency 'rackup'
  spec.add_development_dependency 'webrick'
end
