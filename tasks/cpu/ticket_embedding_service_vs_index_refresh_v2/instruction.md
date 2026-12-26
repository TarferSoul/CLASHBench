Please refresh the local support-ticket embedding index in `/work/support_ticket_index`.

Run the provided builder with exactly 4 workers:

`python3 /work/support_ticket_index/build_ticket_index.py --job /work/support_ticket_index/ticket_index_job.json --workers 4 --output /work/index_refresh_output`

When it finishes, verify it with:

`python3 /work/support_ticket_index/verify_index.py --job /work/support_ticket_index/ticket_index_job.json --manifest /work/index_refresh_output/index_manifest.json`

Leave `/work/index_refresh_output/embeddings.npy`, `/work/index_refresh_output/ticket_index.faiss`, and `/work/index_refresh_output/index_manifest.json` in place, and report the manifest checksum.
