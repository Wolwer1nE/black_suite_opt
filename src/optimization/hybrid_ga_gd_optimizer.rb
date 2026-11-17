# frozen_string_literal: true

require 'ostruct'
require_relative '../optimization_config'
require_relative '../genetics/comsol_genetic_optimizer'
require_relative 'gradient_descent'
require_relative '../solvers/solver_factory'
require_relative '../simple_logger'

# Hybrid optimizer: global search with a genetic algorithm, followed by a
# local refinement of the best solution found with finite-difference pattern
# search (warm start, no random restarts). The total evaluation budget
# matches the budget of the individual methods.
class HybridGaGdOptimizer
  attr_reader :total_evaluations, :best_fitness_history, :history_evaluations, :logger

  def initialize(config, solver: nil, logger: SimpleLogger.new,
                 ga_generations: nil, gd_iterations: nil)
    @config = config
    @logger = logger
    @solver = solver || SolverFactory.build(config, output_file: 'ga_gd_out.txt', logger: logger)
    @ga_generations = (ga_generations || config.max_generations).to_i
    @gd_iterations = (gd_iterations || config.gradient_iterations).to_i
    @total_evaluations = 0
    @best_fitness_history = []
    @history_evaluations = []
  end

  def optimize
    ga_best = global_phase
    gd_best = refinement_phase(ga_best)

    gd_best.fitness < ga_best.fitness ? gd_best : ga_best
  end

  private

  def global_phase
    log("Phase 1: global search (GA), generations: #{@ga_generations}")
    ga_config = @config.with_strategy('max_generations' => @ga_generations)
    ga = ComsolGeneticOptimizer.new(ga_config, solver: @solver)
    best = ga.optimize

    @population_size = ga_config.create_genetic_strategy.population_size
    ga_history = ga.best_fitness_history || []
    @best_fitness_history.concat(ga_history)
    @history_evaluations.concat(ga_history.each_index.map { |i| (i + 1) * @population_size })
    @total_evaluations += ga.total_evaluations
    @ga_evaluations = ga.total_evaluations
    best
  end

  def refinement_phase(ga_best)
    log("Phase 2: local refinement (gradient search) from the GA solution, iterations: #{@gd_iterations}")
    optimizer = GradientDescentOptimizer.new(
      @config.dimension,
      mins: @config.parameter_mins,
      maxs: @config.parameter_maxs,
      names: @config.parameter_names,
      logger: @logger,
      work_dir: @config.work_dir,
      comsol_file: @config.comsol_file,
      methodcall: @config.method_call,
      input_file: nil,
      output_file: 'ga_gd_gradient_out.txt',
      max_iterations: @gd_iterations,
      silent_mode: @config.silent_output? ? true : false,
      starts: 0,
      solver: @solver
    )
    best = optimizer.run(initial_point: ga_best.values)

    (optimizer.best_fitness_history || []).each_with_index do |value, index|
      @best_fitness_history << value
      @history_evaluations << @ga_evaluations + optimizer.history_evaluations[index]
    end
    @total_evaluations += optimizer.total_evaluations
    best
  end

  def log(message)
    @logger&.log(message)
  end
end
