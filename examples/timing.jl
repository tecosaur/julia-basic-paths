# The fastest of a few runs, in milliseconds: enough to tell a factor of two from noise, and no more
fastest(f; runs::Int = 5) = round(1000 * minimum(@elapsed(f()) for _ in 1:runs); digits = 3)
