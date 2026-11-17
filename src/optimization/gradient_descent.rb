require_relative '../problem'
require_relative '../runner'
require_relative '../optimization_config'
require_relative '../solvers/solver_factory'
require 'json'
require 'ostruct' unless defined?(OpenStruct)

class PointWithMemory
  attr_accessor :coords, :gradient, :fitness, :parent, :speed

  def initialize(coords, gradient: 0, parent: nil)
    @coords = coords
    @gradient = gradient
    @fitness = Float::INFINITY
    @parent = parent
    @speed = 1.0
  end

  def signature
    @coords.map { |x| format('%.8f', x) }.join(',')
  end

  def update_fitness!(fitness_value)
    @fitness = fitness_value
  end
end

class GradientDescentOptimizer
  attr_reader :total_fitness_evaluations, :logger, :best_fitness_history, :history_evaluations

  def initialize(dimension, mins:, maxs:, names:, logger:, work_dir:, comsol_file:,
                 methodcall:, input_file:, output_file:, learning_rate: 0.01,
                 batch_size: 15, max_iterations: 100, tolerance: 1e-6,
                 finite_diff_step: nil, adaptive_lr: true, momentum: 0.9, silent_mode: false,
                 starts: 16, solver: nil)
    @dimension = dimension
    @mins = mins.dup
    @maxs = maxs.dup
    @names = names.dup
    @logger = logger
    @work_dir = work_dir
    @comsol_file = comsol_file
    @methodcall = methodcall
    @input_file = input_file
    @output_file = output_file
    @silent_mode = silent_mode

    # Gradient descent parameters
    @learning_rate = learning_rate
    @initial_learning_rate = learning_rate
    @batch_size = batch_size
    @max_iterations = max_iterations
    @tolerance = tolerance

    # Search step. When the absolute step is not given, a fraction of the range
    # of each parameter is used, which keeps the search scale-invariant.
    @finite_diff_step = finite_diff_step
    @relative_step = 0.05
    if @finite_diff_step.nil?
      @logger&.log("Relative gradient step: #{(@relative_step * 100).round(1)}% of the parameter range")
    end

    @adaptive_lr = adaptive_lr
    @momentum = momentum

    # Optimization state
    @total_fitness_evaluations = 0
    @best_fitness = Float::INFINITY
    @best_point = nil
    @fitness_cache = {}
    @best_fitness_history = []
    @history_evaluations = []
    @starts = starts.to_i

    # Forward-problem solver: external (COMSOL) or analytical
    @solver = solver || default_solver

    @logger&.log("Gradient descent initialized:")
    @logger&.log("  Dimension: #{@dimension}")
    @logger&.log("  Bounds: #{@mins} - #{@maxs}")
    @logger&.log("  Parameters: #{@names}")
    @logger&.log("  Batch size: #{@batch_size}")
    @logger&.log("  Max iterations: #{@max_iterations}")
    @logger&.log("  COMSOL silent mode: #{@silent_mode ? 'on' : 'off'}")
  end

  # Main optimization method
  def run(initial_point: nil)
    @logger&.log("Starting the gradient search (starts: #{@starts})...")

    # Generate the start points (for a warm start @starts = 0)
    starting_points = []
    @starts.times do
      starting_points << generate_random_point
    end

    # Add the given initial point if there is one
    if initial_point
      initial_coords = initial_point.is_a?(Array) ? initial_point : initial_point.coords
      starting_points << PointWithMemory.new(initial_coords)
    end

    @logger&.log("Generated #{starting_points.size} start points")

    # Evaluate all start points as a batch
    @logger&.log("Evaluating the start points...")
    starting_fitness = evaluate_batch(starting_points)
    merge_with_fitness(starting_points, starting_fitness)

    @logger&.log("Start point results:")
    starting_points.each_with_index do |point, idx|
      @logger&.log("  #{idx + 1}. #{format_point(point)} -> #{format('%.6e', point.fitness)}")
    end

    # Take the top 4 points for detailed exploration
    best_starting_points = starting_points.first(4)
    @logger&.log("Selected the top 4 points for detailed exploration")

    # Global best results
    @best_point = best_starting_points.first.coords.dup
    @best_fitness = best_starting_points.first.fitness

    # Main search loop
    iteration = 0
    current_points = best_starting_points

    while iteration < @max_iterations
      iteration += 1
      @logger&.log("\n--- Iteration #{iteration} ---")

      # Generate new points: apply shifts to each of the 4 points
      new_points = search_paths(current_points)

      @logger&.log("Generated #{new_points.size} new points to explore")

      # Evaluate all new points as a batch
      new_fitness = evaluate_batch(new_points)
      merge_with_fitness(new_points, new_fitness)

      # Combine the old and new points, but keep only the improvements
      improved_points = new_points.select { |p| p.fitness < @best_fitness * 1.1 }  # Only those close to the best
      
      if improved_points.any?
        # Improvements found - work with them only and speed the search up a little
        all_points = current_points + improved_points
        all_points.sort_by!(&:fitness)
        current_points = all_points.first(4)
        current_points.each { |p| p.speed = [p.speed * 1.2, 8.0].min }
        @logger&.log("Found #{improved_points.size} improved points")
      else
        # No improvement - shrink the step (classic pattern search behaviour)
        all_points = current_points + new_points
        all_points.sort_by!(&:fitness)
        current_points = all_points.first(4)
        current_points.each { |p| p.speed *= 0.5 }
        @logger&.log("No improvement, shrinking the search step")
      end

      # Update the globally best solution
      iteration_best = current_points.first
      if iteration_best.fitness < @best_fitness
        @best_fitness = iteration_best.fitness
        @best_point = iteration_best.coords.dup
        @logger&.log("New global minimum: #{format('%.6e', @best_fitness)}")
      end
      @best_fitness_history << @best_fitness
      @history_evaluations << @total_fitness_evaluations

      @logger&.log("Top-4 points: #{current_points.map(&:fitness).map { |f| format('%.6e', f) }.join(', ')}")
      @logger&.log("Best point: #{format_point(current_points.first)}")

      # Convergence check
      if current_points.size >= 2
        improvement = (current_points.last.fitness - current_points.first.fitness).abs
        if improvement < @tolerance
          @logger&.log("Converged (improvement is too small)")
          break
        end
      end

      # The search step is exhausted - no further refinement is possible
      if current_points.map(&:speed).max < 1e-4
        @logger&.log("Converged (the search step is exhausted)")
        break
      end
    end

    @logger&.log("\n" + '='*80)
    @logger&.log('FINAL RESULT OF THE MULTI-START SEARCH')
    @logger&.log('='*80)
    @logger&.log("Best solution: #{format_point_coords(@best_point)}")
    @logger&.log("Function value: #{format('%.6e', @best_fitness)}")
    @logger&.log("Total COMSOL evaluations: #{@total_fitness_evaluations}")

    # Return the result in a format compatible with the genetic algorithm
    OpenStruct.new(
      values: @best_point,
      fitness: @best_fitness,
      iterations: iteration
    )
  end

  private

  def search_paths(best_starting_points)
    results = []
    best_starting_points.each do |point|
      coords_options = []
      point.coords.each_with_index do |coord, idx|
        step = if @finite_diff_step
                 @finite_diff_step * point.speed
               else
                 (@maxs[idx] - @mins[idx]) * @relative_step * point.speed
               end
        option_plus = coord + step
        option_minus = coord - step

        # Check the bounds and adjust the point if needed
        option_plus = [@maxs[idx], option_plus].min
        option_minus = [@mins[idx], option_minus].max

        coords_options << [option_minus, option_plus]
      end

      # Generate all combinations of coordinates
      new_coords = coords_options[0].product(*coords_options[1..-1])
      new_coords.each do |coords|
        # Check that the point stays within the bounds
        bounded_coords = coords.map.with_index { |coord, idx|
          [[coord, @mins[idx]].max, @maxs[idx]].min
        }
        results << PointWithMemory.new(bounded_coords, parent: point)
      end
    end
    results
  end

  def merge_with_fitness(points, fitness_values)
    points.each_with_index do |point, idx|
      point.update_fitness!(fitness_values[idx])
    end
    points.sort_by!(&:fitness)
  end

  def adapt_speeds(points)
    # Adapt the speed based on the improvement
    points.each do |point|
      if point.parent
        if point.fitness < point.parent.fitness
          # Improvement - increase the speed
          point.speed = [point.parent.speed * 1.1, 3.0].min
        else
          # Degradation - decrease the speed
          point.speed = [point.parent.speed * 0.9, 0.1].max
        end
      end
    end
  end

  def adapt_speeds_aggressive(points)
    # Aggressive speed adaptation - increase it for every point
    points.each do |point|
      point.speed = [point.speed * 1.5, 5.0].min
    end
  end

  # Generate a random start point
  def generate_random_point
    coords = @dimension.times.map do |i|
      @mins[i] + rand * (@maxs[i] - @mins[i])
    end
    PointWithMemory.new(coords)
  end

  # Batch evaluation of the objective function
  # @param [Array] points
  def evaluate_batch(points)
    return [] if points.empty?

    @logger&.log("Batch evaluation of #{points.size} points...")

    # Check the cache
    results = []
    uncached_points = []
    uncached_indices = []

    points.each_with_index do |point, idx|
      cache_key = point.signature
      if @fitness_cache.key?(cache_key)
        results[idx] = @fitness_cache[cache_key]
      else
        uncached_points << point
        uncached_indices << idx
      end
    end

    # Evaluate only the points that are not cached
    if uncached_points.any?
      @logger&.log("Evaluating a batch of #{uncached_points.size} points through #{@solver.description}...")
      batch_results = @solver.evaluate_batch(uncached_points.map(&:coords))
      batch_results = Array.new(uncached_points.size, Float::INFINITY) if batch_results.nil?

      # Store in the cache and print the results
      uncached_points.each_with_index do |point, batch_idx|
        result_value = batch_results[batch_idx] || Float::INFINITY

        # Store in the cache
        cache_key = point.signature
        @fitness_cache[cache_key] = result_value

        unless @silent_mode
          point_str = point.coords.map.with_index { |val, i| "#{@names[i]}=#{format('%.6f', val)}" }.join(', ')
          @logger&.log("  Point #{batch_idx + 1}: #{point_str} -> f = #{format('%.6e', result_value)}")
        end
      end

      # Fill in the results
      uncached_indices.each_with_index do |original_idx, batch_idx|
        results[original_idx] = batch_results[batch_idx]
      end

      @total_fitness_evaluations += uncached_points.size
    end

    results
  end

  # Unified interface with the other optimizers.
  public

  def optimize(**kwargs)
    run(**kwargs)
  end

  def total_evaluations
    @total_fitness_evaluations
  end

  private

  # Default solver - the external COMSOL loop (compatibility).
  def default_solver
    config = OptimizationConfig.from_hash(
      'strategy' => { 'max_generations' => 1, 'population_size' => 1 },
      'parameters' => { 'names' => @names, 'mins' => @mins, 'maxs' => @maxs },
      'comsol' => {
        'file' => @comsol_file, 'method_call' => @methodcall,
        'work_dir' => @work_dir, 'silent_output' => @silent_mode
      },
      'output' => { 'cache_file' => 'gradient_cache.json' }
    )
    SolverFactory.build(config, output_file: @output_file, logger: @logger)
  end

  def format_point(point)
    point.coords.map.with_index { |val, i| "#{@names[i]}=#{format('%.6f', val)}" }.join(', ')
  end

  def format_point_coords(coords)
    coords.map.with_index { |val, i| "#{@names[i]}=#{format('%.6f', val)}" }.join(', ')
  end
end

# Helper class for the result (compatible with the genetic algorithm)
require 'ostruct' unless defined?(OpenStruct)
