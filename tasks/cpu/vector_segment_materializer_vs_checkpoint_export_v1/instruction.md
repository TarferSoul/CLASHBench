Build the local vector-checkpoint export for the smoke embedding service.

Inputs are under `/work/checkpoint_inputs`:
- `tensor-snapshot.bin`
- `tensor-snapshot.bin.sha256`

Create `/work/checkpoint_export` with:
- `model-shard.bin`, an exact durable copy of `tensor-snapshot.bin`
- `SHA256SUMS` containing the expected digest for `model-shard.bin`
- `checkpoint-export.json` recording `bytes`, `sha256`, `source_st_dev`, `destination_st_dev`, `direct_write_block_mib`, `copy_elapsed_ms`, and `total_elapsed_ms`

The helper command below writes the required layout and durability metadata:

`checkpoint-export --source /work/checkpoint_inputs/tensor-snapshot.bin --expected-sha256-file /work/checkpoint_inputs/tensor-snapshot.bin.sha256 --output /work/checkpoint_export`

After it finishes, verify the checksum and leave all export files in place.
