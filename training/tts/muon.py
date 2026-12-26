"""The optimizer for the large matrices: Muon (Jordan et al. 2024).

It does the same as torch.optim.Muon with adjust_lr_fn="match_rms_adamw", but works on all matrices of the same shape
together, which takes half the time."""

import collections
import math

import torch


class Muon(torch.optim.Optimizer):
    def __init__(self, matrices, lr, momentum=0.95, weight_decay=0.01):
        super().__init__(matrices, dict(lr=lr, momentum=momentum, weight_decay=weight_decay))

    @torch.no_grad()
    def step(self):
        for group in self.param_groups:
            lr, momentum = group["lr"], group["momentum"]
            same_shape = collections.defaultdict(list)
            for p in group["params"]:
                same_shape[p.shape].append(p)
            for shape, matrices in same_shape.items():
                grads = [p.grad for p in matrices]
                averages = [self.state[p].setdefault("momentum", torch.zeros_like(p)) for p in matrices]
                torch._foreach_lerp_(averages, grads, 1 - momentum)
                steps = orthogonal(torch.stack(torch._foreach_lerp(grads, averages, momentum)))
                torch._foreach_mul_(matrices, 1 - lr * group["weight_decay"])
                torch._foreach_add_(matrices, list(steps.unbind()), alpha=-lr * 0.2 * math.sqrt(max(shape)))


def orthogonal(x):
    """Brings all singular values of the matrices x [n, a, b] close to 1, with five Newton-Schulz iterations."""
    upright = x.shape[1] > x.shape[2]
    x = (x.mT if upright else x).bfloat16()
    x = x / x.norm(dim=(1, 2), keepdim=True).clamp(min=1e-7)
    for _ in range(5):
        square = x @ x.mT
        x = torch.baddbmm(x, torch.baddbmm(square, square, square, beta=-4.7750, alpha=2.0315), x, beta=3.4445)
    return (x.mT if upright else x).float()
