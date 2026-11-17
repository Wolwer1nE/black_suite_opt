class GeneticStrategy
  attr_accessor :population_size,
                :iterations,
                :crossover_prob,
                :mutation_prob,
                :tournament_size,
                :epsilon,
                :max_stagnant_epochs,
                :elite_count

  def initialize(population_size:,
                 iterations:,
                 crossover_prob:,
                 mutation_prob:,
                 tournament_size:,
                 epsilon: 1e-6,
                 max_stagnant_epochs: 5,
                 elite_count: 2)
    @population_size = population_size
    @iterations = iterations
    @crossover_prob = crossover_prob
    @mutation_prob = mutation_prob
    @tournament_size = tournament_size
    @epsilon = epsilon
    @max_stagnant_epochs = max_stagnant_epochs
    @elite_count = elite_count
  end

  # Classic strategy - traditional GA parameters
  def self.classic(population_size: 30, iterations: 100)
    new(
      population_size: population_size,
      iterations: iterations,
      crossover_prob: 0.6,           # Moderate crossover probability
      mutation_prob: 0.05,           # Low mutation probability
      tournament_size: 3,            # Small tournament size
      epsilon: 1e-6,
      max_stagnant_epochs: 10,       # More patience with stagnation
      elite_count: 1                 # Minimal elitism
    )
  end

  # Elite strategy - more elitism and selection
  def self.elite(population_size: 50, iterations: 150)
    new(
      population_size: population_size,
      iterations: iterations,
      crossover_prob: 0.8,           # High crossover probability
      mutation_prob: 0.02,           # Very low mutation to preserve good genes
      tournament_size: 5,            # Larger tournament size - stronger selection
      epsilon: 1e-8,
      max_stagnant_epochs: 15,       # More patience
      elite_count: 5                 # Many elite individuals
    )
  end

  # Super-elite strategy - maximum elitism and precision
  def self.super_elite(population_size: 100, iterations: 200)
    new(
      population_size: population_size,
      iterations: iterations,
      crossover_prob: 0.9,           # Very high crossover probability
      mutation_prob: 0.01,           # Minimal mutation
      tournament_size: 7,            # Very strict selection
      epsilon: 1e-10,                # High precision
      max_stagnant_epochs: 25,       # Maximum patience
      elite_count: 10                # Many elite individuals
    )
  end

  # Adaptive strategy for complex problems
  def self.adaptive(population_size: 75, iterations: 300)
    new(
      population_size: population_size,
      iterations: iterations,
      crossover_prob: 0.7,           # Balanced crossover
      mutation_prob: 0.08,           # Higher mutation for diversity
      tournament_size: 4,            # Moderate selection
      epsilon: 1e-8,
      max_stagnant_epochs: 20,
      elite_count: 3                 # Moderate elitism
    )
  end

  def description
    case
    when @elite_count >= 10 && @mutation_prob <= 0.01
      "Super-elite strategy: maximum elitism, minimal mutation"
    when @elite_count >= 5 && @crossover_prob >= 0.8
      "Elite strategy: high elitism, active crossover"
    when @mutation_prob >= 0.05 && @elite_count <= 3
      "Adaptive strategy: balanced exploration and exploitation"
    else
      "Classic strategy: traditional GA parameters"
    end
  end
end

