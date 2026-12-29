"""Step 3 (Mac). Teaches the model with LoRA. The model itself isn't changed; what it learns goes in adapter/.
Usage: python train.py MODEL [--iters N] [--batch 2] [--lr 5e-5] [--rank 8] [--layers 16] [--out adapter] [--resume]
It saves every 100 steps. --resume goes on from the last save."""
import argparse
import json
from pathlib import Path

import mlx.core as mx
import mlx.optimizers as optim
import numpy as np
from mlx_lm import load
from mlx_lm.tuner.trainer import TrainingArgs, TrainingCallback, train
from mlx_lm.tuner.utils import linear_to_lora_layers, print_trainable_parameters

from common import HERE, chat, wait_until_safe


class Examples:
    """Tokens plus where the answer starts, so only the answer is learned."""

    def __init__(self, path, tok, limit):
        end = tok.encode("<|im_end|>\n", add_special_tokens=False)
        self.rows, skipped = [], 0
        for r in map(json.loads, open(path)):
            p = chat(tok, r["system"], r["user"])
            t = p + tok.encode(r["answer"], add_special_tokens=False) + end
            if len(t) > limit:
                skipped += 1
            else:
                self.rows.append((t, len(p)))
        print(f"{path}: {len(self.rows)} examples, {skipped} too long, longest {max(len(t) for t, _ in self.rows)} tokens")

    def __len__(self):
        return len(self.rows)

    def __getitem__(self, i):
        return self.rows[i]


class Log(TrainingCallback):
    def __init__(self, path):
        self.path = path

    def _add(self, d):
        with open(self.path, "a") as f:
            f.write(json.dumps({k: v for k, v in d.items() if isinstance(v, (int, float))}) + "\n")

    on_val_loss_report = _add

    def on_train_loss_report(self, d):
        self._add(d)
        wait_until_safe()


def main():
    a = argparse.ArgumentParser()
    a.add_argument("model")
    a.add_argument("--iters", type=int, default=0, help="0 means once through the examples")
    a.add_argument("--batch", type=int, default=2)
    a.add_argument("--lr", type=float, default=5e-5)
    a.add_argument("--rank", type=int, default=8)
    a.add_argument("--layers", type=int, default=16)
    a.add_argument("--limit", type=int, default=3300, help="longest example, in tokens")
    a.add_argument("--out", default=str(HERE / "adapter"))
    a.add_argument("--resume", action="store_true")
    a = a.parse_args()
    np.random.seed(0)
    mx.random.seed(0)
    model, tok = load(a.model)
    data, valid = Examples(HERE / "train.jsonl", tok, a.limit), Examples(HERE / "valid.jsonl", tok, a.limit)
    iters = a.iters or len(data) // a.batch
    model.freeze()
    lora = {"rank": a.rank, "scale": 20.0, "dropout": 0.0}
    linear_to_lora_layers(model, a.layers, lora)
    print_trainable_parameters(model)
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    (out / "adapter_config.json").write_text(json.dumps({"fine_tune_type": "lora", "num_layers": a.layers, "lora_parameters": lora}, indent=1))
    start = 0
    if a.resume:
        base = out / "resume.safetensors"
        start = json.loads((out / "start.json").read_text())
        saves = sorted(out.glob("[0-9]*_adapters.safetensors"))
        if saves:
            start += int(saves[-1].name.split("_")[0])
            saves[-1].replace(base)
            for p in saves[:-1]:
                p.unlink()
        if base.exists():
            model.load_weights(str(base), strict=False)
        np.random.seed(start)
        print("going on after step", start)
    (out / "start.json").write_text(json.dumps(start))
    if start >= iters:
        return print("already finished")
    plan = optim.join_schedules([optim.linear_schedule(0, a.lr, 50), optim.cosine_decay(a.lr, max(iters - 50, 1), a.lr / 10)], [50])
    lr = lambda step: plan(step + start)
    wait_until_safe()
    train(model, optim.AdamW(learning_rate=lr, weight_decay=0.01), data, valid,
          TrainingArgs(batch_size=a.batch, iters=iters - start, val_batches=min(40, len(valid) // a.batch), steps_per_report=10, steps_per_eval=200,
                       steps_per_save=100, max_seq_length=a.limit + 32, adapter_file=str(out / "adapters.safetensors"), grad_checkpoint=True),
          training_callback=Log(out / "log.jsonl"))


if __name__ == "__main__":
    main()
