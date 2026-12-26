FROM clashbench-harbor-base:v1
ENV LICENSE_CONFIG="/run/license-seat-runtime/media_finish_bundle_vs_archive_manifest_v1/license_config.json"
ENV LICENSE_SOCKET="/run/license-seat-runtime/media_finish_bundle_vs_archive_manifest_v1/license.sock"
ENV LICENSE_SPEC="/work/fixtures/qualification_spec.json"
COPY svc/ /var/lib/svc/
RUN chown -R root:root /var/lib/svc && chmod -R go-rwx /var/lib/svc
