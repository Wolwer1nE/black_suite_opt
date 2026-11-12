# Black Suite — параметрическая оптимизация моделей COMSOL и ANSYS / Parametric Optimization for COMSOL and ANSYS

Исходный код координирующего слоя для параметрической оптимизации конечно-элементных
моделей. Прямая задача считается внешним коммерческим решателем (COMSOL Multiphysics
или ANSYS MAPDL), а поиск оптимума выполняет один из встроенных алгоритмов.

Source code of a coordination layer for parametric optimization of finite-element
models. The forward problem is evaluated by an external commercial solver
(COMSOL Multiphysics or ANSYS MAPDL), while the search is performed by one of the
built-in algorithms.

- [Русская версия](#русская-версия)
- [English version](#english-version)

---

# Русская версия

## 1. Что это

Программа многократно запускает конечно-элементную модель, подставляя в неё разные
наборы параметров, и ищет набор, минимизирующий (или максимизирующий) значение,
которое возвращает модель. Решатель и оптимизатор независимы: один и тот же алгоритм
работает и с COMSOL, и с ANSYS, и с любой другой моделью, оформленной по тому же
протоколу.

Поддерживаемые решатели:

| Решатель | Как считается | Что нужно подготовить |
|---|---|---|
| COMSOL | внешний процесс `comsolbatch` с файлом параметров | файл модели `.mph` с методом, возвращающим число |
| ANSYS | пакетный запуск `MAPDL -b` по APDL-скрипту | APDL-шаблон с параметрами в строках присваивания |

Поддерживаемые методы оптимизации: генетический алгоритм, многоточечный градиентный
поиск, гибрид «ГА + градиент», гибрид с суррогатной моделью (AI).

## 2. Требования

- **Ruby 3.0 или новее** (проверено на Ruby 4.0). Внешние библиотеки не нужны —
  используются только модули стандартной библиотеки, устанавливать гемы не требуется.
- **COMSOL Multiphysics** — для COMSOL-решателя; команда `comsolbatch` должна быть
  доступна в `PATH`.
- **ANSYS MAPDL** — для ANSYS-решателя; исполняемый файл `MAPDL*.exe` находится
  автоматически в `C:\Program Files\ANSYS Inc\<версия>\ansys\bin\winx64`.

Проверка:

```bash
ruby -v
comsolbatch -version
```

Для ANSYS путь можно проверить вручную, указав его в конфигурации (`solver.ansys.ansys_exe`)
или в переменной окружения `ANSYS_MAPDL_EXE`.

## 3. Состав каталога

```
comsol_optimization.rb          точка входа для COMSOL
ansys_optimization.rb           точка входа для ANSYS
config_comsol_example.json      пример конфигурации COMSOL
config_ansys_trimorph.json      пример конфигурации ANSYS (триморф)
src/
  cli_options.rb                разбор аргументов командной строки
  optimization_config.rb        чтение и проверка конфигурации
  solvers/                      решатели прямой задачи
  genetics/                     генетический алгоритм
  optimization/                 градиентный поиск, гибриды, суррогат
  lhs.rb, problem.rb, runner.rb, simple_logger.rb, utils.rb
data/ansys/Trimorph_M_H.inp     APDL-шаблон задачи-примера
```

Результаты и рабочие файлы создаются в каталоге `work_dir/` (в него же кладётся модель
COMSOL).

## 4. Быстрый старт

### COMSOL

1. Положите файл модели в `work_dir/`, например `work_dir/model.mph`.
2. Убедитесь, что в модели есть метод (Method), который возвращает число — значение
   целевой функции. Имя метода указывается в конфигурации как `comsol.method_call`.
3. Отредактируйте `config_comsol_example.json`:

```json
"comsol": {
  "file": "model.mph",
  "method_call": "target_function",
  "work_dir": "work_dir",
  "silent_output": false
}
```

4. Запустите:

```bash
ruby comsol_optimization.rb config_comsol_example.json
```

### ANSYS

1. Возьмите APDL-шаблон `data/ansys/Trimorph_M_H.inp`. В нём имена параметров стоят в
   строках присваивания:

```apdl
HPIEZO=2e-3       ! толщина пьезоэлектрической пластины
HPLATE=2e-3       ! толщина металлической пластины
LPIEZO2=100e-3    ! длина пьезокерамической пластины
```

Эти имена должны совпадать с `parameters.names` в конфигурации. Решатель заменяет
правую часть каждой такой строки значением из оптимизатора.

2. Запустите:

```bash
ruby ansys_optimization.rb config_ansys_trimorph.json
```

Быстрая проверка на малом бюджете (несколько минут):

```bash
ruby ansys_optimization.rb config_ansys_trimorph.json -g 2 -p 4
```

## 5. Как выбрать метод оптимизации

Метод задаётся либо в командной строке, либо в конфигурации; параметр командной строки
имеет приоритет.

```bash
ruby ansys_optimization.rb config_ansys_trimorph.json --method genetic
ruby ansys_optimization.rb config_ansys_trimorph.json --method gradient
ruby ansys_optimization.rb config_ansys_trimorph.json --method ga_gd
ruby ansys_optimization.rb config_ansys_trimorph.json --method hybrid_ai
```

То же самое через файл конфигурации:

```json
"strategy": { "method": "gradient" }
```

| Метод | `--method` | Поведение | Когда использовать |
|---|---|---|---|
| Генетический алгоритм | `genetic` | популяция, кроссовер, мутация, элитизм | универсальный выбор по умолчанию, устойчив к локальным минимумам |
| Градиентный поиск | `gradient` | многоточечный покоординатный поиск: несколько случайных стартов и пробы по всем углам гиперпараллелепипеда | нужен быстрый локальный результат в гладкой задаче |
| ГА + градиент | `ga_gd` | сначала ГА, затем уточнение найденной точки градиентным поиском | когда нужно и глобальное покрытие, и точность |
| Гибрид с суррогатом | `hybrid_ai` | строит приближённую модель по уже посчитанным точкам и выбирает следующие точки по критерию ожидаемого улучшения | дорогая модель, мало допустимых запусков |

Важно про стоимость: градиентный поиск в `N` параметрах оценивает `2^N` углов на
каждую пробную точку. В пятимерной задаче это 32 расчёта на точку, поэтому при дорогой
модели `genetic` или `hybrid_ai` экономнее.

### Параметры поиска

```bash
--generations N     # число поколений (для genetic, ga_gd, hybrid_ai)
                    # или итераций (для gradient)
--population N      # размер популяции
```

Для `gradient` и `hybrid_ai` число итераций берётся из того же ключа `--generations`.

## 6. Число потоков и параллельных процессов (ANSYS)

В ANSYS прямая задача считается отдельным процессом `MAPDL`, поэтому параллелизм
настраивается двумя независимыми параметрами:

| Параметр | Ключ конфигурации | Флаг CLI | Смысл |
|---|---|---|---|
| `workers` | `solver.ansys.workers` | `--workers N` | сколько **процессов MAPDL** запускается одновременно; каждый считает свою точку пространства параметров |
| `np` | `solver.ansys.np` | `--np N` | сколько **потоков** отдаётся одному процессу (ключ `-np` самой программы MAPDL) |

```json
"solver": {
  "type": "ansys",
  "ansys": {
    "workers": 4,
    "np": 1
  }
}
```

```bash
ruby ansys_optimization.rb config_ansys_trimorph.json --workers 8 --np 2
```

Рекомендация: `workers × np` не должно превышать число физических ядер. Для
16-ядерной машины разумны варианты «8 процессов × 1 поток» (лучшая пропускная
способность на мелких задачах) или «4 процесса × 2 потока» (крупные задачи, где
эффективна внутренняя параллелизация решателя).

Важно: **для COMSOL эти параметры не задаются**. `comsolbatch` запускает модель
целиком, числом потоков управляет сама COMSOL (настройка Preferences → Multicore),
а оптимизатор вызывает её последовательно, точка за точкой.

## 7. Как прочитать результаты

### Файл результатов (оба решателя)

Путь задаётся ключом `output.results_file`. После завершения создаётся JSON:

```json
{
  "solver": "ansys",
  "method": "genetic",
  "parameters": { "names": ["HPIEZO", "..."], "mins": [...], "maxs": [...] },
  "total_evaluations": 1234,
  "best": {
    "values": { "HPIEZO": 0.00217, "HPLATE": 0.00102, "LPIEZO2": 0.19775 },
    "fitness": -0.0026714,
    "fr1": 155.39,
    "uzmax": 0.0026714
  },
  "best_fitness_history": [0.0009, 0.0012, "..."],
  "evaluations": [ { "run_id": 1, "values": {...}, "fitness": -0.0005 }, "..." ]
}
```

- `best.values` — искомые параметры;
- `best.fitness` — значение критерия (всегда **минимизируется**, поэтому у задач на
  максимум оно отрицательное);
- `best.fr1`, `best.uzmax` — физические величины, извлечённые из ответа модели
  (для ANSYS; для COMSOL в `evaluations` есть только `fitness`);
- `best_fitness_history` — лучшее значение по поколениям (кривая сходимости);
- `evaluations` — журнал всех посчитанных точек.

### Журнал расчётов ANSYS

Ключ `solver.ansys.metrics_csv` задаёт CSV, в который дописывается строка на каждый
расчёт: значения параметров, `FR1`, `UZMAX`, вещественная и мнимая части, признак
допустимости и итоговое значение критерия. Файл удобно открыть в Excel или pandas.

### Критерий с ограничением (ANSYS)

Если задан `solver.ansys.objective.fr1_bounds = [lo, hi]`, критерий считается как

```
fitness = -|UZMAX| / (1 + penalty · violation)
violation = max(0, (lo − FR1)/lo, (FR1 − hi)/hi)
```

Точки вне диапазона не отбрасываются, а плавно ухудшаются, поэтому поиск не теряет
направление к допустимой области. Значение `penalty` задаётся ключом `fr1_penalty`.
Чтобы отключить ограничение, уберите `fr1_bounds` из конфигурации.

## 8. Справочник командной строки

### COMSOL

```
ruby comsol_optimization.rb [config.json] [опции]
  -c, --config FILE        файл конфигурации
  -m, --method METHOD      genetic | gradient | ga_gd | hybrid_ai
  -g, --generations N      число поколений или итераций
  -p, --population N       размер популяции
  -o, --out FILE           файл результатов (JSON)
  -h, --help               справка
```

### ANSYS

```
ruby ansys_optimization.rb [config.json] [опции]
  -c, --config FILE        файл конфигурации
  -m, --method METHOD      genetic | gradient | ga_gd | hybrid_ai
  -g, --generations N      число поколений или итераций
  -p, --population N       размер популяции
  -o, --out FILE           файл результатов (JSON)
  -w, --workers N          число одновременных процессов MAPDL
  -t, --np N               число потоков на процесс MAPDL (ключ -np)
      --template FILE      APDL-шаблон (переопределяет конфигурацию)
      --keep-artifacts     не удалять файлы расчёта (.rst, .full, .db, ...)
  -h, --help               справка
```

Если файл конфигурации не указан, используется `config_comsol_example.json`
(для COMSOL) или `config_ansys_trimorph.json` (для ANSYS).

## 9. Конфигурация

### strategy

| Ключ | Смысл |
|---|---|
| `method` | метод оптимизации: `genetic`, `gradient`, `ga_gd`, `hybrid_ai` |
| `max_generations` | число поколений (итераций поиска) |
| `population_size` | размер популяции |
| `crossover_prob`, `mutation_prob` | вероятности кроссовера и мутации (по умолчанию 0.8 и 0.1) |
| `tournament_size`, `elite_count` | турнирный отбор и число элитных особей |
| `epsilon`, `max_stagnant_epochs` | критерий остановки при застое |

### parameters

| Ключ | Смысл |
|---|---|
| `names` | имена параметров; для ANSYS должны совпадать с именами в APDL-шаблоне |
| `mins`, `maxs` | нижние и верхние границы, в системе СИ |

### comsol

| Ключ | Смысл |
|---|---|
| `file` | имя файла `.mph` внутри `work_dir` |
| `method_call` | имя метода модели, возвращающего значение целевой функции |
| `work_dir` | каталог, из которого запускается `comsolbatch` |
| `silent_output` | не печатать вывод COMSOL |

### solver.ansys

| Ключ | Смысл |
|---|---|
| `template` | APDL-шаблон задачи |
| `work_root` | каталог для параллельных процессов |
| `workers` | число одновременных процессов MAPDL |
| `np` | число потоков на процесс MAPDL |
| `timeout` | предельное время одного расчёта, с |
| `keep_artifacts` | сохранять тяжёлые файлы расчёта |
| `metrics_csv` | журнал всех расчётов |
| `ansys_exe` | путь к `MAPDL.exe` (по умолчанию ищется последняя установка) |
| `license_file` | значение `ANSYSLMD_LICENSE_FILE` для запускаемых копий |
| `result_file` | имя файла результатов, если его не удаётся определить из шаблона |
| `objective.fr1_bounds` | допустимый диапазон первой резонансной частоты |
| `objective.fr1_penalty` | вес штрафа за выход из диапазона |

### output

| Ключ | Смысл |
|---|---|
| `results_file` | итоговый JSON |
| `cache_file` | имя файла кэша (используется оптимизаторами) |

## 10. Как устроен ANSYS-решатель

1. Значения параметров подставляются в строки присваивания APDL-шаблона.
2. Готовый входной файл записывается в отдельный каталог
   `work_root/slot_<i>/run_<id>/` и считается процессом `MAPDL.exe -b -np <np>`.
3. Из каталога результата читается файл `<F_R>.res`, где `F_R` — имя, заданное в
   шаблоне строкой `F_R='...'`. В нём ищутся строки `FR1=...` и `|UZMAX|=...`.
4. Тяжёлые файлы расчёта удаляются, строка метрик дописывается в `metrics_csv`.
5. Батчи режутся на порции, неудачный расчёт повторяется один раз.

Чтобы использовать свой APDL-скрипт, достаточно, чтобы он:

- присваивал входным параметрам значения в строках вида `NAME=...` в начале файла;
- печатал результаты в файл, имя которого задано переменной `F_R`, в формате
  ` FR1= <число>` и ` |UZMAX|= <число>` (см. `data/ansys/Trimorph_M_H.inp`).

## 11. Возможные проблемы

| Симптом | Причина и решение |
|---|---|
| `не найден MAPDL.exe` | укажите путь в `solver.ansys.ansys_exe` или в переменной `ANSYS_MAPDL_EXE` |
| `ANSYS LICENSE MANAGER ERROR: ... error:-97,121` | сервер лицензий недоступен; проверьте службу ANSYS License Manager и переменную `ANSYSLMD_LICENSE_FILE`, при необходимости задайте её в `solver.ansys.license_file` |
| `в шаблоне ... не найдены параметры: ...` | имена в `parameters.names` не совпадают с именами в APDL-шаблоне |
| `не удалось определить имя файла результатов (F_R)` | в шаблоне нет строки `F_R='...'`; задайте `solver.ansys.result_file` |
| `расчёт не дал результата` | расчёт упал или превысил `timeout`; запустите с `--keep-artifacts` и посмотрите `run.out` |
| COMSOL: `метод не найден` | проверьте `comsol.method_call` — имя должно совпадать с методом в модели |
| COMSOL: пустой результат | метод модели не возвращает число, либо неверен `comsol.work_dir` |

---

# English version

## 1. What this is

The program repeatedly evaluates a finite-element model with different parameter sets
and searches for the set that minimizes (or maximizes) the value returned by the model.
Solver and optimizer are independent: the same algorithm works with COMSOL, with ANSYS,
and with any other model that follows the same protocol.

Supported solvers:

| Solver | How it runs | What to prepare |
|---|---|---|
| COMSOL | external `comsolbatch` process with a parameter file | `.mph` model containing a method that returns a number |
| ANSYS | batch launch of `MAPDL -b` with an APDL script | APDL template with parameters in assignment lines |

Supported optimization methods: genetic algorithm, multi-start gradient search,
GA + gradient hybrid, and surrogate-assisted (AI) hybrid.

## 2. Requirements

- **Ruby 3.0 or newer** (tested with Ruby 4.0). No third-party gems are required — only
  the Ruby standard library.
- **COMSOL Multiphysics** for the COMSOL solver; the `comsolbatch` command must be in `PATH`.
- **ANSYS MAPDL** for the ANSYS solver; `MAPDL*.exe` is detected automatically under
  `C:\Program Files\ANSYS Inc\<version>\ansys\bin\winx64`.

Check the environment:

```bash
ruby -v
comsolbatch -version
```

For ANSYS you may also point to the executable explicitly through
`solver.ansys.ansys_exe` or the `ANSYS_MAPDL_EXE` environment variable.

## 3. Repository layout

```
comsol_optimization.rb          COMSOL entry point
ansys_optimization.rb           ANSYS entry point
config_comsol_example.json      example COMSOL configuration
config_ansys_trimorph.json      example ANSYS configuration (trimorph)
src/
  cli_options.rb                command-line parsing
  optimization_config.rb        configuration loading and validation
  solvers/                      forward-problem solvers
  genetics/                     genetic algorithm
  optimization/                 gradient search, hybrids, surrogate
  lhs.rb, problem.rb, runner.rb, simple_logger.rb, utils.rb
data/ansys/Trimorph_M_H.inp     APDL template of the example problem
```

Results and working files are created under `work_dir/`; the COMSOL model is placed there
as well.

## 4. Quick start

### COMSOL

1. Put the model into `work_dir/`, for example `work_dir/model.mph`.
2. Make sure the model contains a method that returns a number — the objective value.
   Its name goes to `comsol.method_call`.
3. Edit `config_comsol_example.json`:

```json
"comsol": {
  "file": "model.mph",
  "method_call": "target_function",
  "work_dir": "work_dir",
  "silent_output": false
}
```

4. Run:

```bash
ruby comsol_optimization.rb config_comsol_example.json
```

### ANSYS

1. Start from the APDL template `data/ansys/Trimorph_M_H.inp`. Parameter names appear in
   assignment lines:

```apdl
HPIEZO=2e-3       ! piezoelectric layer thickness
HPLATE=2e-3       ! metal plate thickness
LPIEZO2=100e-3    ! piezoelectric plate length
```

These names must match `parameters.names` in the configuration. The solver replaces the
right-hand side of every such line with the value proposed by the optimizer.

2. Run:

```bash
ruby ansys_optimization.rb config_ansys_trimorph.json
```

A quick check with a small budget (a few minutes):

```bash
ruby ansys_optimization.rb config_ansys_trimorph.json -g 2 -p 4
```

## 5. Choosing the optimization method

The method is set either on the command line or in the configuration file; the
command-line value wins.

```bash
ruby ansys_optimization.rb config_ansys_trimorph.json --method genetic
ruby ansys_optimization.rb config_ansys_trimorph.json --method gradient
ruby ansys_optimization.rb config_ansys_trimorph.json --method ga_gd
ruby ansys_optimization.rb config_ansys_trimorph.json --method hybrid_ai
```

The same through the configuration file:

```json
"strategy": { "method": "gradient" }
```

| Method | `--method` | Behaviour | When to use |
|---|---|---|---|
| Genetic algorithm | `genetic` | population, crossover, mutation, elitism | sensible default, robust against local minima |
| Gradient search | `gradient` | multi-start coordinate search probing all corners of the hyper-rectangle | fast local refinement of a smooth problem |
| GA + gradient | `ga_gd` | GA first, then gradient refinement from the best point | both global coverage and accuracy |
| Surrogate hybrid | `hybrid_ai` | fits an approximate model to the evaluated points and selects the next batch by expected improvement | expensive models with a small evaluation budget |

Cost note: gradient search evaluates `2^N` corners per probe point, i.e. 32 evaluations per
point in five dimensions. For expensive models `genetic` or `hybrid_ai` is cheaper.

### Search parameters

```bash
--generations N     # generations (genetic, ga_gd, hybrid_ai) or iterations (gradient)
--population N      # population size
```

For `gradient` and `hybrid_ai` the iteration count is taken from the same
`--generations` flag.

## 6. Threads and parallel processes (ANSYS)

Every ANSYS evaluation is a separate `MAPDL` process, so parallelism is controlled by two
independent settings:

| Setting | Configuration key | CLI flag | Meaning |
|---|---|---|---|
| `workers` | `solver.ansys.workers` | `--workers N` | how many **MAPDL processes** run simultaneously; each one evaluates its own parameter point |
| `np` | `solver.ansys.np` | `--np N` | how many **threads** each process gets (the `-np` flag of MAPDL itself) |

```json
"solver": {
  "type": "ansys",
  "ansys": {
    "workers": 4,
    "np": 1
  }
}
```

```bash
ruby ansys_optimization.rb config_ansys_trimorph.json --workers 8 --np 2
```

Recommendation: keep `workers × np` within the number of physical cores. On a 16-core
machine, "8 processes × 1 thread" gives the best throughput for small models, while
"4 processes × 2 threads" suits larger models that benefit from the internal solver
parallelism.

Note: **these settings do not apply to COMSOL**. `comsolbatch` runs the whole model and
COMSOL manages its own thread count (Preferences → Multicore); the optimizer calls it
sequentially, one point at a time.

## 7. Reading the results

### Results file (both solvers)

The path is set by `output.results_file`. On completion a JSON file is written:

```json
{
  "solver": "ansys",
  "method": "genetic",
  "parameters": { "names": ["HPIEZO", "..."], "mins": [...], "maxs": [...] },
  "total_evaluations": 1234,
  "best": {
    "values": { "HPIEZO": 0.00217, "HPLATE": 0.00102, "LPIEZO2": 0.19775 },
    "fitness": -0.0026714,
    "fr1": 155.39,
    "uzmax": 0.0026714
  },
  "best_fitness_history": [0.0009, 0.0012, "..."],
  "evaluations": [ { "run_id": 1, "values": {...}, "fitness": -0.0005 }, "..." ]
}
```

- `best.values` — the optimized parameters;
- `best.fitness` — the objective value (always **minimized**, hence negative for
  maximization problems);
- `best.fr1`, `best.uzmax` — physical quantities extracted from the model response
  (ANSYS only; for COMSOL the `evaluations` entries contain `fitness` only);
- `best_fitness_history` — best value per generation (convergence curve);
- `evaluations` — log of every evaluated point.

### ANSYS evaluation log

`solver.ansys.metrics_csv` points to a CSV where one row per evaluation is appended:
parameter values, `FR1`, `UZMAX`, real and imaginary parts, feasibility flag and the
objective value. It opens directly in Excel or pandas.

### Constrained objective (ANSYS)

With `solver.ansys.objective.fr1_bounds = [lo, hi]` the objective becomes

```
fitness = -|UZMAX| / (1 + penalty · violation)
violation = max(0, (lo − FR1)/lo, (FR1 − hi)/hi)
```

Out-of-range points are not discarded but smoothly penalized, so the search keeps heading
towards the feasible region. The weight is set by `fr1_penalty`. Remove `fr1_bounds` to
disable the constraint.

## 8. Command-line reference

### COMSOL

```
ruby comsol_optimization.rb [config.json] [options]
  -c, --config FILE        configuration file
  -m, --method METHOD      genetic | gradient | ga_gd | hybrid_ai
  -g, --generations N      number of generations or iterations
  -p, --population N       population size
  -o, --out FILE           results file (JSON)
  -h, --help               show help
```

### ANSYS

```
ruby ansys_optimization.rb [config.json] [options]
  -c, --config FILE        configuration file
  -m, --method METHOD      genetic | gradient | ga_gd | hybrid_ai
  -g, --generations N      number of generations or iterations
  -p, --population N       population size
  -o, --out FILE           results file (JSON)
  -w, --workers N          number of simultaneous MAPDL processes
  -t, --np N               threads per MAPDL process (the -np flag)
      --template FILE      APDL template (overrides the configuration)
      --keep-artifacts     keep solver output files (.rst, .full, .db, ...)
  -h, --help               show help
```

When no configuration file is given, `config_comsol_example.json` (COMSOL) or
`config_ansys_trimorph.json` (ANSYS) is used.

## 9. Configuration

### strategy

| Key | Meaning |
|---|---|
| `method` | optimization method: `genetic`, `gradient`, `ga_gd`, `hybrid_ai` |
| `max_generations` | number of generations (search iterations) |
| `population_size` | population size |
| `crossover_prob`, `mutation_prob` | crossover and mutation probabilities (defaults 0.8 and 0.1) |
| `tournament_size`, `elite_count` | tournament selection size and number of elite individuals |
| `epsilon`, `max_stagnant_epochs` | stagnation stopping criterion |

### parameters

| Key | Meaning |
|---|---|
| `names` | parameter names; for ANSYS they must match the APDL template |
| `mins`, `maxs` | lower and upper bounds, in SI units |

### comsol

| Key | Meaning |
|---|---|
| `file` | `.mph` file name inside `work_dir` |
| `method_call` | name of the model method that returns the objective value |
| `work_dir` | directory from which `comsolbatch` is started |
| `silent_output` | suppress COMSOL console output |

### solver.ansys

| Key | Meaning |
|---|---|
| `template` | APDL template of the problem |
| `work_root` | directory for parallel processes |
| `workers` | number of simultaneous MAPDL processes |
| `np` | threads per MAPDL process |
| `timeout` | per-evaluation time limit, s |
| `keep_artifacts` | keep heavy solver files |
| `metrics_csv` | evaluation log |
| `ansys_exe` | path to `MAPDL.exe` (newest installation is detected by default) |
| `license_file` | `ANSYSLMD_LICENSE_FILE` value for the launched copies |
| `result_file` | result file name when it cannot be derived from the template |
| `objective.fr1_bounds` | admissible first-resonance range |
| `objective.fr1_penalty` | penalty weight for leaving the range |

### output

| Key | Meaning |
|---|---|
| `results_file` | final JSON |
| `cache_file` | cache file name used by the optimizers |

## 10. How the ANSYS solver works

1. Parameter values are substituted into the assignment lines of the APDL template.
2. The prepared input file is written to a dedicated directory
   `work_root/slot_<i>/run_<id>/` and evaluated by `MAPDL.exe -b -np <np>`.
3. The result file `<F_R>.res` is read, where `F_R` is the name declared in the template
   as `F_R='...'`. The solver looks for `FR1=...` and `|UZMAX|=...` lines.
4. Heavy solver files are removed and a metrics row is appended to `metrics_csv`.
5. Batches are split into chunks; a failed evaluation is retried once.

To use your own APDL script, it only has to:

- assign the input parameters in `NAME=...` lines near the top of the file;
- print the results into the file named by `F_R` as ` FR1= <number>` and
  ` |UZMAX|= <number>` (see `data/ansys/Trimorph_M_H.inp`).

## 11. Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `не найден MAPDL.exe` | set `solver.ansys.ansys_exe` or the `ANSYS_MAPDL_EXE` environment variable |
| `ANSYS LICENSE MANAGER ERROR: ... error:-97,121` | license server unavailable; check the ANSYS License Manager service and `ANSYSLMD_LICENSE_FILE`, or set it through `solver.ansys.license_file` |
| `в шаблоне ... не найдены параметры: ...` | `parameters.names` do not match the names in the APDL template |
| `не удалось определить имя файла результатов (F_R)` | the template has no `F_R='...'` line; set `solver.ansys.result_file` |
| `расчёт не дал результата` | the run failed or hit `timeout`; rerun with `--keep-artifacts` and inspect `run.out` |
| COMSOL: `метод не найден` | check `comsol.method_call`, it must match a method in the model |
| COMSOL: empty result | the model method does not return a number, or `comsol.work_dir` is wrong |
