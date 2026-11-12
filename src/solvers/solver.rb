# frozen_string_literal: true

# Единый интерфейс решателя прямой задачи.
#
# Оптимизаторы работают не с COMSOL напрямую, а с этим интерфейсом, поэтому
# одну и ту же оптимизацию можно прогнать как по дорогой внешней модели, так и
# по аналитической (тестовый контур).
class Solver
  # @param candidates [Array<Array<Float>>] точки в пространстве параметров
  # @return [Array<Float>] значения fitness (минимизируются)
  def evaluate_batch(_candidates)
    raise NotImplementedError, "#{self.class} должен реализовать #evaluate_batch"
  end

  def evaluate(candidate)
    evaluate_batch([candidate]).first
  end

  def description
    self.class.name
  end
end
