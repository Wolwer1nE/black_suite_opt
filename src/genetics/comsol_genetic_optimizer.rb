require_relative '../utils'
require_relative '../problem'
require_relative '../runner'
require_relative 'individual'
require_relative '../simple_logger'
require_relative '../solvers/solver_factory'
require 'json'

class ComsolGeneticOptimizer
  attr_reader :total_evaluations, :cache, :logger, :best_fitness_history

  def initialize(config, solver: nil)
    @config = config
    @strategy = config.create_genetic_strategy
    @logger = SimpleLogger.new

    setup_parameters
    setup_population
    setup_cache
    setup_solver(solver)
  end

  def optimize
    @logger.log("Starting genetic optimization...")
    @logger.log("Population: #{@strategy.population_size}, Generations: #{@strategy.iterations}")

    evaluate_population(@population)

    @strategy.iterations.times do |generation|
      @generation = generation
      @logger.log("Generation #{generation + 1}/#{@strategy.iterations}")

      evolve_generation
      evaluate_population(@population)

      log_best_individual(generation)

      break if check_convergence
    end

    save_results
    get_best_individual
  end

  private

  def setup_parameters
    @dimension = @config.dimension
    @names = @config.parameter_names
    @mins = @config.parameter_mins
    @maxs = @config.parameter_maxs
    @work_dir = @config.work_dir
    @total_evaluations = 0
  end

  def setup_population
    @population = []
    @strategy.population_size.times do |i|
      values = generate_random_values
      individual = Individual.new(i, values, mins: @mins, maxs: @maxs, names: @names)
      @population << individual
    end
    @logger.log("Created a population of #{@population.size} individuals")
  end

  def setup_cache
    @cache = {}
    @best_fitness_history = []  # Array of the best fitness values for each epoch
    #load_existing_cache
  end

  def setup_solver(solver)
    # By default - the previous COMSOL solver with the same output file.
    @solver = solver || SolverFactory.build(@config, output_file: 'demo_out.txt', logger: @logger)
    @logger.log("Solver configured: #{@solver.description}")
  end

  def generate_random_values
    @dimension.times.map { |i| @mins[i] + rand * (@maxs[i] - @mins[i]) }
  end

  def evaluate_population(population)
    to_evaluate = filter_unevaluated(population)
    return if to_evaluate.empty?

    @logger.log("Evaluating #{to_evaluate.size} individuals...")

    results = @solver.evaluate_batch(to_evaluate.map(&:values))
    assign_fitness_values(to_evaluate, results)

    @total_evaluations += to_evaluate.size
    @logger.log("Evaluated #{to_evaluate.size} individuals")
  end

  def filter_unevaluated(population)
    population.select { |individual| !cached?(individual) }
  end

  def cached?(individual)
    cache_key = individual.values.map { |v| v.round(8) }.join('_')
    if @cache.key?(cache_key)
      individual.fitness = @cache[cache_key][:fitness]
      true
    else
      false
    end
  end

  def assign_fitness_values(individuals, results)
    individuals.each_with_index do |individual, index|
      fitness = results[index] || Float::INFINITY
      individual.fitness = fitness

      cache_key = individual.values.map { |v| v.round(8) }.join('_')
      @cache[cache_key] = {
        fitness: fitness,
        values: individual.values.dup
      }
    end
  end

  def evolve_generation
    @population.sort_by!(&:fitness)

    # Analyze the state of the population
    analyze_population_diversity
    adapt_parameters

    # Keep the elite WITHOUT mutation
    elite_count = [@strategy.elite_count, 1].max
    elite = @population.first(elite_count)

    # Create the new generation
    new_population = []

    # Add the elite unchanged
    new_population.concat(elite.map { |ind| copy_individual(ind) })

    # Fill the rest of the population
    while new_population.size < @strategy.population_size
      # Adaptive tournament selection
      parent1 = adaptive_tournament_selection
      parent2 = adaptive_tournament_selection

      # Crossover with a diversity check
      children = smart_crossover(parent1, parent2)

      # Adaptive mutation
      children = children.map { |child| adaptive_mutate(child) }

      # Add the children while there is room
      children.each do |child|
        new_population << child if new_population.size < @strategy.population_size
      end
    end

    @population = new_population
  end

  def analyze_population_diversity
    return if @population.size < 2

    # Compute the average distance between individuals
    distances = []
    @population.each_with_index do |ind1, i|
      @population[i+1..-1].each do |ind2|
        distance = euclidean_distance(ind1.values, ind2.values)
        distances << distance
      end
    end

    @diversity = distances.empty? ? 0 : distances.sum / distances.size
    @logger.log("Population diversity: #{@diversity.round(6)}")
  end

  def euclidean_distance(values1, values2)
    sum = values1.zip(values2).map { |v1, v2| (v1 - v2) ** 2 }.sum
    Math.sqrt(sum)
  end

  def adapt_parameters
    # Adapt the tournament size depending on the generation
    progress = (@generation || 0).to_f / @strategy.iterations

    # At the start - more exploration (smaller tournament)
    # At the end - more exploitation (larger tournament)
    @current_tournament_size = [2 + (progress * 3).round, 7].min

    # Adapt the mutation rate depending on diversity
    @current_mutation_rate = if @diversity && @diversity < 0.001
      [@strategy.mutation_prob * 2, 0.5].min  # Increase it when diversity is low
    else
      @strategy.mutation_prob
    end

    @logger.log("Adaptation: tournament=#{@current_tournament_size}, mutation=#{(@current_mutation_rate*100).round(1)}%")
  end

  def adaptive_tournament_selection
    candidates = @population.sample(@current_tournament_size)

    # Add randomness to keep diversity up
    if rand < 0.1  # 10% chance of picking a non-best individual
      candidates.sample
    else
      candidates.min_by(&:fitness)
    end
  end

  def smart_crossover(parent1, parent2)
    # Check how similar the parents are
    distance = euclidean_distance(parent1.values, parent2.values)

    # Compute a relative threshold from the size of the search space
    max_possible_distance = euclidean_distance(@mins, @maxs)
    relative_threshold = max_possible_distance * 0.05  # 5% of the maximum distance

    if distance < relative_threshold  # Relatively similar parents
      # Force diversity
      child1 = copy_individual(parent1)
      child2 = generate_diverse_individual(parent1)
      [child1, child2]
    else
      # Regular crossover
      perform_crossover([parent1, parent2])
    end
  end

  def perform_crossover(parents)
    parent1, parent2 = parents

    if rand < @strategy.crossover_prob
      actual_crossover(parent1, parent2)
    else
      [copy_individual(parent1), copy_individual(parent2)]
    end
  end

  def actual_crossover(parent1, parent2)
    # Use the binary representation for crossover
    genome1 = parent1.genome
    genome2 = parent2.genome

    # Single-point crossover over the genome
    crossover_point = rand(genome1.length)

    child1_genome = genome1[0...crossover_point] + genome2[crossover_point..-1]
    child2_genome = genome2[0...crossover_point] + genome1[crossover_point..-1]

    # Create new individuals and decode the genomes into values
    child1 = Individual.new(next_id, parent1.values.dup, mins: @mins, maxs: @maxs, names: @names)
    child2 = Individual.new(next_id, parent2.values.dup, mins: @mins, maxs: @maxs, names: @names)

    child1.genome = child1_genome
    child2.genome = child2_genome

    child1.values = child1.decode
    child2.values = child2.decode

    [child1, child2]
  end

  def generate_diverse_individual(reference)
    # Copy the reference and mutate it through its binary representation
    diverse_individual = copy_individual(reference)

    # Apply strong binary mutation to create diversity
    # Raise the mutation rate to 0.1 (10% of the bits)
    heavily_mutated = diverse_individual.mutate(mutation_rate: 0.1)
    heavily_mutated.id = next_id

    heavily_mutated
  end

  def adaptive_mutate(individual)
    # Use the adaptive mutation rate
    mutated = individual.mutate(mutation_rate: @current_mutation_rate)
    mutated.id = next_id
    mutated
  end

  def copy_individual(individual)
    Individual.new(next_id, individual.values.dup, mins: @mins, maxs: @maxs, names: @names)
  end

  def next_id
    @next_id ||= @population.size
    @next_id += 1
  end

  def log_best_individual(generation)
    best = @population.min_by(&:fitness)
    @best_fitness_history << best.fitness  # Store the best fitness value of the current epoch
    @logger.log("Best: #{format_individual(best)}")
  end

  def format_individual(individual)
    params = individual.values.map.with_index do |val, i|
      "#{@names[i]}=#{val.round(6)}"
    end.join(', ')

    "#{params}, fitness=#{individual.fitness.round(4)}"
  end
  def process_stagnant?
    return false if @best_fitness_history.size < @strategy.max_stagnant_epochs

    last = @best_fitness_history.last
    @best_fitness_history.last(@strategy.max_stagnant_epochs).all? do |x|
      (x-last).abs < @strategy.epsilon
    end
  end
  def check_convergence
    return true if process_stagnant?
    false
  end

  def get_best_individual
    @population.min_by(&:fitness)
  end

  def load_existing_cache
    cache_file = File.join(@work_dir, @config.cache_file)
    return unless File.exist?(cache_file)

    begin
      cache_data = JSON.parse(File.read(cache_file))

      if cache_compatible?(cache_data)
        @cache = cache_data['cache'] || {}
        @best_fitness_history = cache_data['best_fitness_history'] || []  # Restore the history of the best values
        @logger.log("Cache loaded: #{@cache.size} entries")
        @logger.log("Fitness history loaded: #{@best_fitness_history.size} epochs") if @best_fitness_history.any?
      else
        @logger.log("Cache is incompatible, starting empty")
      end
    rescue => e
      @logger.log("Cache load error: #{e.message}")
    end
  end

  def cache_compatible?(cache_data)
    cache_data['dimension'] == @dimension &&
    cache_data['names'] == @names &&
    cache_data['mins'] == @mins &&
    cache_data['maxs'] == @maxs &&
    cache_data['comsol_file'] == @config.comsol_file &&
    cache_data['methodcall'] == @config.method_call
  end

  def save_results
    save_cache
    log_final_statistics
  end

  def save_cache
    timestamp = Time.now.strftime("%Y%m%d_%H%M%S")
    cache_file = File.join(@work_dir, "optimization_cache_#{timestamp}.json")

    cache_data = {
      total_evaluations: @total_evaluations,
      timestamp: Time.now.strftime("%Y-%m-%d %H:%M:%S"),
      dimension: @dimension,
      names: @names,
      mins: @mins,
      maxs: @maxs,
      comsol_file: @config.comsol_file,
      methodcall: @config.method_call,
      best_fitness_history: @best_fitness_history,
      cache: @cache
    }

    File.write(cache_file, JSON.pretty_generate(Utils.json_safe(cache_data)))
    @logger.log("Cache saved: #{cache_file}")
  end

  def log_final_statistics
    best = get_best_individual
    @logger.log("Optimization finished!")
    @logger.log("Total evaluations: #{@total_evaluations}")
    @logger.log("Best result: #{format_individual(best)}")
  end
end
