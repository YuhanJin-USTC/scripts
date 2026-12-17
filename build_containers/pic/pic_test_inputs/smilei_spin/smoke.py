import math

dt = 0.05
bc = [["periodic", "periodic"]]

Main(
    geometry = "1Dcartesian",
    reference_angular_frequency_SI = 2.0 * math.pi * 299792458.0 / 0.8e-6,
    maxwell_solver = "Yee",
    interpolator = "momentum-conserving",
    interpolation_order = 2,
    cell_length = [0.25],
    number_of_cells = [16],
    number_of_patches = [2],
    timestep = dt,
    simulation_time = 2.0 * dt,
    EM_boundary_conditions = bc,
    solve_poisson = False,
    print_every = 1,
)

Vectorization(mode="off")
Antenna(field="Jy", space_profile=-1.0, time_profile=tconstant(start=0.5 * dt))

Species(
    name = "e_spin",
    pusher = "boris+TBMT+SG",
    sg_vacuum = False,
    is_test = True,
    position_initialization = "regular",
    momentum_initialization = "cold",
    particles_per_cell = 1,
    mass = 1.0,
    charge = -1.0,
    number_density = 1.0e-6,
    boundary_conditions = bc,
    spin_initialization = "profile",
    polarization = [0.0, 0.0, 1.0],
)

DiagScalar(every=1, vars=["Utot"])
DiagTrackParticles(species="e_spin", every=2, attributes=["px", "sx", "sy", "sz"])
