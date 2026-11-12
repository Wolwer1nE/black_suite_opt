# frozen_string_literal: true

require_relative '../genetics/comsol_genetic_optimizer'
require_relative 'hybrid_ai_optimizer'
require_relative 'hybrid_ga_gd_optimizer'
require_relative 'gradient_descent'
require_relative '../solvers/solver_factory'
require_relative '../simple_logger'

# Единая точка создания оптимизаторов для параметрических задач.
class OptimizerFactory
  def self.build(config, solver: nil, logger: SimpleLogger.new)
    case config.optimizer_method
    when 'hybrid_ai', 'hybrid', 'ai'
      HybridAIOptimizer.new(config, solver: solver)
    when 'genetic', 'ga', nil
      ComsolGeneticOptimizer.new(config, solver: solver)
    when 'ga_gd', 'hybrid_ga_gd'
      HybridGaGdOptimizer.new(config, solver: solver, logger: logger)
    when 'gradient', 'gradient_descent'
      GradientDescentOptimizer.new(
        config.dimension,
        mins: config.parameter_mins,
        maxs: config.parameter_maxs,
        names: config.parameter_names,
        logger: logger,
        work_dir: config.work_dir,
        comsol_file: config.comsol_file,
        methodcall: config.method_call,
        input_file: nil,
        output_file: 'gradient_out.txt',
        max_iterations: config.gradient_iterations,
        silent_mode: config.silent_output? ? true : false,
        solver: solver || SolverFactory.build(config, output_file: 'gradient_out.txt', logger: logger)
      )
    else
      raise ArgumentError, "Неизвестный метод оптимизации: #{config.optimizer_method.inspect}"
    end
  end
end
