IRQ Suspension Kernel Patch
===========================

### Overview

This repo contains the experiments that have accompanied our Linux kernel patch for
[irqsuspend](https://git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git/commit/?id=80b6f094756f).

See commit
[d59592c](https://github.com/martinkarsten/irqsuspend/tree/d59592c6f98d68facc56006d3ad20693ba10dfc1)
for the version used to produce the numbers in the
[cover letter](https://git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git/commit/?id=80b6f094756f9a9e7d1e40208683ba5b8538d590)
for the original epoll version.

The current commit also contains the experiments for the corresponding Linux kernel patch for io_uring in
[patches/io-uring/](patches/io-uring/) and [results/io-uring](results/io-uring).

### Feedback / Questions

Please send any questions or feedback to mkarsten|**at**|uwaterloo.ca.
