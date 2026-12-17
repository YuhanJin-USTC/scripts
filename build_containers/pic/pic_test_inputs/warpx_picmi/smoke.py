import sys

from pywarpx import picmi

n0 = 1.0e19

grid = picmi.Cartesian2DGrid(
    number_of_cells=[16, 16],
    lower_bound=[-0.5, -0.5],
    upper_bound=[0.5, 0.5],
    lower_boundary_conditions=["periodic", "periodic"],
    upper_boundary_conditions=["periodic", "periodic"],
    lower_boundary_conditions_particles=["periodic", "periodic"],
    upper_boundary_conditions_particles=["periodic", "periodic"],
    warpx_max_grid_size=8,
    warpx_blocking_factor=8,
)
solver = picmi.HybridPICSolver(
    grid=grid,
    Te=10.0,  # eV
    n0=n0,
    gamma=1.0,
    n_floor=5.0e17,
    substeps=2,
    use_rkf45=False,
)
sim = picmi.Simulation(
    solver=solver,
    time_step_size=2.0e-9,
    max_steps=2,
    warpx_numprocs=[1, int(sys.argv[1])] if len(sys.argv) > 1 else None,
    particle_shape=1,
    warpx_current_deposition_algo="direct",
)

# Initialize the grid field used by Ohm's law.
initial_b = picmi.AnalyticInitialField(
    Bx_expression="0",
    By_expression="0",
    Bz_expression="0.1",
    warpx_do_initial_div_cleaning=False,
)
sim.add_applied_field(initial_b)
ions = picmi.Species(
    name="ions",
    charge="q_e",
    mass=4.0 * picmi.constants.m_p,
    initial_distribution=picmi.UniformDistribution(
        density=n0,
        directed_velocity=[0.0, 0.0, 0.0],
        rms_velocity=[0.0, 0.0, 0.0],
    ),
)
sim.add_species(
    ions,
    layout=picmi.GriddedLayout(grid=grid, n_macroparticle_per_cell=[2, 2]),
)
sim.add_diagnostic(picmi.ReducedDiagnostic(diag_type="ParticleNumber", name="counts", period=2))
sim.step()
