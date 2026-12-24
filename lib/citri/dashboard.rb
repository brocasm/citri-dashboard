# frozen_string_literal: true

require_relative 'dashboard/version'
require_relative 'dashboard/config'
require_relative 'dashboard/recorder'
require_relative 'dashboard/rack_support'
require_relative 'dashboard/shutdown'
require_relative 'dashboard/middleware'
require_relative 'dashboard/publisher'
require_relative 'dashboard/proxy'
require_relative 'dashboard/control'
require_relative 'router'

module Citri
  module Dashboard
  end
end
