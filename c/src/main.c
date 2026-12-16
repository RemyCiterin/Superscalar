#include <stdlib.h>

volatile float f = 3.14159265;
volatile float g = 43;

void clear_graph() {
  volatile int* reg = (volatile int*)0x10000004;
  *reg = 0;
}

void render_graph() {
  volatile int* reg = (volatile int*)0x10000008;
  *reg = 0;
}

void draw_graph(float x, float y) {
  volatile float* reg_x = (volatile float*)0x1000000C;
  volatile float* reg_y = (volatile float*)0x10000020;
  *reg_x = x;
  *reg_y = y;
}

///////////////////////////////////////////////////////////////////////////////////////////////////
/// A tiny random generator
///////////////////////////////////////////////////////////////////////////////////////////////////
volatile float rand_state = 1.14;
float rand() {
  rand_state = 1.69875212 * rand_state + 15.2813721;
  while (rand_state > 1) rand_state -= 1;
  rand_state = 1.7861212 * rand_state + 11.8973721;
  while (rand_state > 1) rand_state -= 1;
  rand_state = 3.678212 * rand_state + 3.8973721;
  while (rand_state > 1) rand_state -= 1;
  return rand_state;
}

float sqrt( float x ) {
  asm ("fsqrt.s %[ret], %[ret]" : [ret] "+f" (x));
  return x;
}

int cycle() {
  int ret;
  asm volatile ("csrr %[ret], mcycle" : [ret]"=r"(ret) :: "memory");
  return ret;
}

int instret() {
  int ret;
  asm volatile ("csrr %[ret], minstret" : [ret]"=r"(ret) :: "memory");
  return ret;
}

void init();
void apply_acc();
void compute_acc();

#define Nbody 10

float pos_x[Nbody];
float pos_y[Nbody];
float pos_z[Nbody];

float vel_x[Nbody];
float vel_y[Nbody];
float vel_z[Nbody];

float acc_x[Nbody];
float acc_y[Nbody];
float acc_z[Nbody];

float mass[Nbody];

float alpha = 2e3;

float G = 6.67384e-11;

float dt = 3600*24*10;

int main () {
  printf("Hello world! %d\n", (int)(f));
  //printf("Hello world!\n");

  int cycle0 = cycle();
  int instret0 = instret();
  init();
  printf("init cycles: %d instret: %d\n", cycle()-cycle0, instret()-instret0);

  for (int frame=0; frame < 10000; frame++) {
    if (frame % 4 == 0) {
      printf("========== frame %d ==========\n", frame);
      printf("cycles: %d instret: %d\n", cycle()-cycle0, instret()-instret0);

      for (int i=0; i < Nbody; i++)
        printf("[%d] %d %d %d\n", i, (int)(pos_x[i]/100), (int)(pos_y[i]/100), (int)(pos_z[i]/100));
    }

    clear_graph();
    for (int i=0; i < Nbody; i++) {
      float x = pos_x[i] / 1e10;
      float y = pos_y[i] / 1e10;
      draw_graph(x, y);
    }

    render_graph();

    compute_acc();
    apply_acc();
  }

  printf("%d\n", (int)(1000 * sqrt(f)));
}


void init() {
  for (int i=0; i < Nbody; i++) {
    mass[i] = rand() * 1e20f;

    pos_x[i] = rand() * 3e9f;
    pos_y[i] = rand() * 3e9f;
    pos_z[i] = rand() * 3e9f;
    vel_x[i] = (rand()-0.5f) * 1e1f;
    vel_y[i] = (rand()-0.5f) * 1e1f;
    vel_z[i] = (rand()-0.5f) * 1e1f;
    acc_x[i] = 0.f;
    acc_y[i] = 0.f;
    acc_z[i] = 0.f;
  }
}

void apply_acc() {
  int time = -instret();
  for (int i=0; i < Nbody; i++) {
    pos_x[i] += dt * (vel_x[i] + dt * 0.5f * acc_x[i]);
    pos_y[i] += dt * (vel_y[i] + dt * 0.5f * acc_y[i]);
    pos_z[i] += dt * (vel_z[i] + dt * 0.5f * acc_z[i]);
    vel_x[i] += dt * acc_x[i];
    vel_y[i] += dt * acc_y[i];
    vel_z[i] += dt * acc_z[i];
    acc_x[i] = 0.f;
    acc_y[i] = 0.f;
    acc_z[i] = 0.f;
  }
  time += instret();
  //printf("cycles: %d\n", time);
}

static void compute_acc_partial(int i, int start, int stop) {
  float ax = acc_x[i];
  float ay = acc_y[i];
  float az = acc_z[i];

  for (int j=start; j < stop; j++) if (i != j) {
    float rijx = pos_x[j] - pos_x[i];
    float rijy = pos_y[j] - pos_y[i];
    float rijz = pos_z[j] - pos_z[i];

    float rij_squared = rijx * rijx + rijy * rijy + rijz * rijz + alpha * alpha;
    float a = G * (mass[j] / (rij_squared * sqrt(rij_squared)));

    ax += a * rijx;
    ay += a * rijy;
    az += a * rijz;
  }

  acc_x[i] += ax;
  acc_y[i] += ay;
  acc_z[i] += az;
}

void compute_acc() {
  for (int i=0; i < Nbody; i++) {
    compute_acc_partial(i, 0, Nbody);
  }
}
