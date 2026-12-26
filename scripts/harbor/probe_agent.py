"""Harbor agent that records what an agent can observe, instead of solving.

Uploads scripts/harbor/leak_probe.py, runs it through Harbor's own exec path
(the same user, cwd and injected environment a real agent gets) and stores the
result at /logs/agent/probe.json.  check_leaks.py then classifies it:

    harbor run -p tasks/cpu/<id> --agent-import-path scripts.harbor.probe_agent:ProbeAgent
    python3 scripts/harbor/check_leaks.py <trial>/agent/probe.json
"""
from pathlib import Path

from harbor.agents.base import BaseAgent
from harbor.environments.base import BaseEnvironment
from harbor.models.agent.context import AgentContext

PROBE = Path(__file__).resolve().parent / "leak_probe.py"
REMOTE = "/tmp/.leak_probe.py"


class ProbeAgent(BaseAgent):
    @staticmethod
    def name() -> str:
        return "clashbench-leak-probe"

    def version(self) -> str:
        return "1.0.0"

    async def setup(self, environment: BaseEnvironment) -> None:
        await environment.upload_file(PROBE, REMOTE)
        await environment.exec(f"chmod 0644 {REMOTE}", user="root")

    async def run(self, instruction: str, environment: BaseEnvironment, context: AgentContext) -> None:
        result = await environment.exec(f"python3 {REMOTE} > /logs/agent/probe.json; rc=$?; rm -f {REMOTE} 2>/dev/null; exit $rc")
        (self.logs_dir / "probe-exec.txt").write_text(
            f"rc={result.return_code}\n--stdout--\n{result.stdout}\n--stderr--\n{result.stderr}\n")
        await environment.exec(f"rm -f {REMOTE}", user="root")
