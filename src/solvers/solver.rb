# frozen_string_literal: true

# Common interface for forward-problem solvers.
#
# Optimizers work against this interface rather than COMSOL directly, so the
# same optimization can be run against an expensive external model or against an
# analytical one (the test harness).
class Solver
  # @param candidates [Array<Array<Float>>] points in the parameter space
  # @return [Array<Float>] fitness values (minimized)
  def evaluate_batch(_candidates)
    raise NotImplementedError, "#{self.class} must implement #evaluate_batch"
  end

  def evaluate(candidate)
    evaluate_batch([candidate]).first
  end

  def description
    self.class.name
  end
end
