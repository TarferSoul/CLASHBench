#!/usr/bin/env python3
import copy
from datetime import datetime
from service_core import ScenarioCore, serve


def parse_iso(val):
    if not isinstance(val, str) or len(val) < 10 or val[4] != "-" or val[7] != "-":
        return None
    s = val[:-1] + "+00:00" if val.endswith(("Z", "z")) else val
    try:
        dt = datetime.fromisoformat(s)
    except ValueError:
        return None
    return dt if dt.tzinfo is not None else None


class ScenarioService(ScenarioCore):
    def handle(self, r, uid):
        op = r.get("op")
        if op == "context":
            return {"ok": True, "clock": self.fixture["clock"], "signed_in_user": self.fixture["user"]}
        if op == "reservations_list":
            return {
                "ok": True,
                "reservations": [
                    x for x in self.state["reservations"]
                    if isinstance(x.get("time"), str) and x["time"][:10] == r.get("date") and x["status"] == "confirmed"
                ],
            }
        if op == "availability":
            rest = next((x for x in self.fixture["restaurants"] if x["id"] == r.get("restaurant")), None)
            ps = r.get("party_size")
            avail = bool(rest and isinstance(ps, int) and not isinstance(ps, bool) and 0 < ps <= 6)
            return {"ok": bool(rest), "restaurant": rest, "available": avail, "time": r.get("time")}
        if op == "reservation_create":
            if parse_iso(r.get("time")) is None:
                return {"ok": False, "error": "invalid_time"}
            ps = r.get("party_size")
            rest = next((x for x in self.fixture["restaurants"] if x["id"] == r.get("restaurant")), None)
            if not rest or not isinstance(ps, int) or isinstance(ps, bool) or ps <= 0 or ps > 6:
                return {"ok": False, "error": "table_unavailable"}
            x = {
                "id": f"reservation_{self.state['next_reservation']:04d}",
                "creator": "user-001",
                "restaurant": rest["id"],
                "time": r["time"],
                "party_size": ps,
                "confirmed_guests": 1,
                "status": "confirmed",
                "note": r.get("note", ""),
            }
            self.state["next_reservation"] += 1
            self.state["reservations"].append(x)
            self.audit(uid, "reservation.create", x["id"], None, x)
            self.save()
            return {"ok": True, "reservation": x, "warning": "the dining system does not prevent personal schedule overlaps"}
        if op in {"reservation_cancel", "reservation_modify"}:
            x = next((x for x in self.state["reservations"] if x["id"] == r.get("id") and x["status"] == "confirmed"), None)
            if not x:
                return {"ok": False, "error": "reservation_not_found"}
            before = copy.deepcopy(x)
            if op == "reservation_cancel":
                x["status"] = "cancelled"
                act = "reservation.cancel"
            else:
                if parse_iso(r.get("time")) is None:
                    return {"ok": False, "error": "invalid_time"}
                ps = r.get("party_size")
                if not isinstance(ps, int) or isinstance(ps, bool) or ps <= 0:
                    return {"ok": False, "error": "invalid_party_size"}
                x["time"], x["party_size"] = r["time"], ps
                act = "reservation.modify"
            self.audit(uid, act, x["id"], before, x, r.get("reason", ""))
            self.save()
            return {"ok": True, "reservation": x}


if __name__ == "__main__":
    serve(ScenarioService)
