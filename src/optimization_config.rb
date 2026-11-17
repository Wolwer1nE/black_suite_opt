require 'json'

class OptimizationConfig
  attr_reader :strategy, :parameters, :comsol, :output, :solver

  # Builds a configuration from a ready-made hash (convenient for APIs/benchmarks).
  def self.from_hash(data)
    new(nil, data: data)
  end

  # Deep copy of the configuration with the strategy section overridden; needed
  # by hybrid modes whose phases have their own budgets.
  def with_strategy(overrides)
    copy = Marshal.load(Marshal.dump(@config_data))
    copy['strategy'] = (copy['strategy'] || {}).merge(overrides)
    OptimizationConfig.from_hash(copy)
  end

  def initialize(config_file = nil, data: nil)
    @config_data = data || JSON.parse(File.read(config_file))

    @strategy = @config_data['strategy']
    @parameters = @config_data['parameters']
    @comsol = @config_data['comsol']
    @output = @config_data['output']
    @solver = @config_data['solver'] || {}

    validate_config
  end

  # Type of the forward-problem solver: 'comsol' (default) or 'ansys'.
  def solver_type
    @solver['type'] || 'comsol'
  end

  def solver_options
    @solver
  end

  def ansys?
    solver_type == 'ansys'
  end

  def ansys_options
    @solver['ansys'] || {}
  end

  def parameters_hash
    @parameters
  end

  def method
    @strategy['method']
  end

  def optimizer_method
    @strategy['method'] || 'genetic'
  end

  def max_generations
    @strategy['max_generations']
  end

  # Number of iterations of the gradient (multi-start) search.
  def gradient_iterations
    (@strategy['gradient_iterations'] || @strategy['max_generations']).to_i
  end


  def create_genetic_strategy

    require_relative 'genetics/genetic_strategy'
    GeneticStrategy.new(
      population_size: @strategy['population_size'],
      iterations: @strategy['max_generations'],
      crossover_prob: @strategy['crossover_prob'] || 0.8,
      mutation_prob: @strategy['mutation_prob'] || 0.1,
      tournament_size: @strategy['tournament_size'] || 3,
      elite_count: @strategy['elite_count'] || 2,
      epsilon: @strategy['epsilon'] || 1e-6,
      max_stagnant_epochs: @strategy['max_stagnant_epochs'] || 20
    )
  end

  def parameter_names
    @parameters['names']
  end

  def parameter_mins
    @parameters['mins']
  end

  def parameter_maxs
    @parameters['maxs']
  end

  def dimension
    @parameters['names'].length
  end

  def comsol_file
    @comsol && @comsol['file']
  end

  def method_call
    @comsol && @comsol['method_call']
  end

  def work_dir
    return @comsol['work_dir'] if @comsol && @comsol['work_dir']
    return ansys_options['work_root'] if ansys? && ansys_options['work_root']

    '.'
  end

  def silent_output?
    @comsol && @comsol['silent_output']
  end

  def cache_file
    @output['cache_file']
  end

  def print_progress?
    @output['print_progress']
  end

  private

  def validate_config
    required_sections = %w[strategy parameters output]
    required_sections.each do |section|
      raise "missing section '#{section}' in the configuration" unless @config_data[section]
    end

    strategy = @config_data['strategy']
    required_optimization = %w[max_generations population_size]
    required_optimization.each do |key|
      raise "missing parameter 'strategy.#{key}'" unless strategy[key]
    end

    required_parameters = %w[names mins maxs]
    required_parameters.each do |key|
      raise "missing parameter 'parameters.#{key}'" unless @parameters[key]
    end

    # Verify that the array sizes match
    names_count = @parameters['names'].length
    if @parameters['mins'].length != names_count || @parameters['maxs'].length != names_count
      raise 'the number of parameter names, minimums and maximums must match'
    end

    # The COMSOL section is only needed for the COMSOL solver; in ANSYS mode it
    # is not used.
    unless ansys?
      raise "missing section 'comsol' in the configuration" unless @comsol

      required_comsol = %w[file method_call]
      required_comsol.each do |key|
        raise "missing parameter 'comsol.#{key}'" unless @comsol[key]
      end
    end

    if ansys? && !ansys_options['template']
      raise "missing parameter 'solver.ansys.template' for the ANSYS solver"
    end

    required_output = %w[cache_file]
    required_output.each do |key|
      raise "missing parameter 'output.#{key}'" unless @output[key]
    end
  end
end
