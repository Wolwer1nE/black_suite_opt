# frozen_string_literal: true

require 'json'
require 'optparse'

# Command-line argument parsing applied on top of the JSON configuration.
#
# Shared class for both entry points: `comsol_optimization.rb` and
# `ansys_optimization.rb`. Arguments given on the command line take precedence
# over the values from the configuration file.
class CliOptions
  METHODS = %w[genetic gradient ga_gd].freeze

  attr_reader :config_file

  # @param argv [Array<String>] command-line arguments (without the program name)
  # @param ansys [Boolean] enable ANSYS-specific options
  # @param default_config [String] default configuration
  def initialize(argv, ansys: false, default_config: nil)
    @ansys = ansys
    @default_config = default_config
    @overrides = {}
    @config_file = nil
    parse(argv)
  end

  # Reads the JSON configuration and applies command-line overrides.
  # @return [Hash] the resulting configuration data
  def load
    unless File.exist?(@config_file)
      raise ArgumentError, "configuration file not found: #{@config_file}"
    end

    data = JSON.parse(File.read(@config_file, encoding: 'bom|utf-8'))
    apply(data)
    data
  end

  private

  def parse(argv)
    OptionParser.new do |opts|
      opts.banner = banner
      define_common(opts)
      define_ansys(opts) if @ansys
      opts.on('-h', '--help', 'show this help') do
        puts opts
        exit 0
      end
    end.parse!(argv)

    # The first positional argument is the configuration path (as in the original
    # `ruby ansys_optimization.rb config.json` call); the -c flag takes priority.
    @config_file ||= argv.first
    @config_file ||= @default_config
  end

  def banner
    program = @ansys ? 'ansys_optimization.rb' : 'comsol_optimization.rb'
    "Usage: ruby #{program} [config.json] [options]"
  end

  def define_common(opts)
    opts.on('-c', '--config FILE', 'configuration file (JSON)') { |value| @config_file = value }
    opts.on('-m', '--method METHOD', "optimization method: #{METHODS.join(', ')}") do |value|
      unless METHODS.include?(value)
        raise OptionParser::InvalidArgument, "#{value} (allowed: #{METHODS.join(', ')})"
      end

      @overrides[:method] = value
    end
    opts.on('-g', '--generations N', Integer, 'number of generations / search iterations') do |value|
      @overrides[:generations] = value
    end
    opts.on('-p', '--population N', Integer, 'population size') do |value|
      @overrides[:population] = value
    end
    opts.on('-o', '--out FILE', 'results file (JSON)') do |value|
      @overrides[:out] = value
    end
  end

  def define_ansys(opts)
    opts.on('-w', '--workers N', Integer,
            'number of concurrent MAPDL processes (default from the configuration)') do |value|
      @overrides[:workers] = value
    end
    opts.on('-t', '--np N', Integer,
            'threads per MAPDL process (the -np switch)') do |value|
      @overrides[:np] = value
    end
    opts.on('--template FILE', 'APDL task template (overrides the configuration)') do |value|
      @overrides[:template] = value
    end
    opts.on('--keep-artifacts', 'keep the solver files (.rst, .full, .db, ...)') do
      @overrides[:keep_artifacts] = true
    end
  end

  def apply(data)
    apply_strategy(data)
    apply_solver(data) if @ansys
    apply_output(data)
  end

  def apply_strategy(data)
    strategy = (data['strategy'] ||= {})

    strategy['method'] = @overrides[:method] if @overrides[:method]
    if @overrides[:generations]
      strategy['max_generations'] = @overrides[:generations]
      strategy['gradient_iterations'] = @overrides[:generations]
    end
    strategy['population_size'] = @overrides[:population] if @overrides[:population]
  end

  def apply_solver(data)
    solver = (data['solver'] ||= {})
    solver['type'] = 'ansys'
    ansys = (solver['ansys'] ||= {})

    ansys['workers'] = @overrides[:workers] if @overrides[:workers]
    ansys['np'] = @overrides[:np] if @overrides[:np]
    ansys['template'] = @overrides[:template] if @overrides[:template]
    ansys['keep_artifacts'] = true if @overrides[:keep_artifacts]
  end

  def apply_output(data)
    output = (data['output'] ||= {})
    output['results_file'] = @overrides[:out] if @overrides[:out]
  end
end
