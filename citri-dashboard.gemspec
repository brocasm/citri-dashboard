# frozen_string_literal: true

require_relative 'lib/citri/dashboard/version'

Gem::Specification.new do |spec|
  spec.name = 'citri-dashboard'
  spec.version = Citri::Dashboard::VERSION
  spec.summary = 'Live metrics and SSE monitoring middleware for Citri'
  spec.description = 'Rack middleware that observes a Citri engine (citri >= 0.1.4) and serves /metrics JSON, an SSE stream and a static dashboard.'
  spec.license = 'MIT'
  spec.author = 'citri-dashboard contributors'
  spec.required_ruby_version = '>= 3.2'
  spec.files = Dir['lib/**/*', 'exe/*', 'LICENSE', 'README.md'].select { |f| File.file?(f) }
  spec.bindir = 'exe'
  spec.executables = ['citri-control']
  spec.add_dependency 'rack', '~> 3.0'
  spec.add_development_dependency 'minitest', '5.25.5'
  spec.add_development_dependency 'rake'
  spec.add_development_dependency 'rackup'
  spec.add_development_dependency 'webrick'
end
