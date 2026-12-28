"""Synthetic chat for the loopback-only Orbit SSH server. Never execute test input."""

import asyncio
import json
import time
import uuid

dialogs = {}


def entry(kind, text, **extra):
    return dict(id=str(uuid.uuid4()), kind=kind, body=text, time=int(time.time() * 1000), **extra)


def sample():
    return [
        entry("user", "Как запомнить последний открытый проект?"),
        entry("tool", "struct Project: Identifiable { … }", name="read", phase="done", input="Models/Project.swift"),
        entry("assistant", "В SwiftUI для этого подойдёт **AppStorage**. Сохраняйте идентификатор проекта, чтобы открыть его при следующем запуске.\n\n```swift\n@AppStorage(\"lastProject\")\nprivate var lastID = \"\"\n```\n\nЕсли проект удалили, покажите список доступных проектов."),
    ]


async def requests(reader):
    # A maximum-sized photo crosses the SSH receive window. Drain it incrementally.
    pending = ""
    while block := await reader.read(32768):
        pending += block
        while "\n" in pending:
            line, pending = pending.split("\n", 1)
            yield json.loads(line)
        if len(pending) > 4 * 1024 * 1024:
            return


async def conversation(process, workspace):
    dialog = dialogs.setdefault(workspace, dict(epoch=str(uuid.uuid4()), rows=sample(), approvals=[]))
    rows = dialog["rows"]
    epoch = dialog["epoch"]
    run = None

    def write(kind, **fields):
        process.stdout.write(json.dumps(dict(type=kind, epoch=epoch, **fields), ensure_ascii=False) + "\n")

    def state(running=False):
        write("state", model="demo-model", running=running, run=run, waiting=False, approvals=dialog["approvals"])

    write("ready", version=1, workspace=workspace, model="demo-model", running=False, waiting=False,
          items=rows, more=True, approvals=dialog["approvals"])
    async for request in requests(process.stdin):
        if request.get("epoch", "").lower() != epoch:
            write("error", code="changed")
            break
        action = request["op"]
        if action == "ping":
            state(run is not None)
        elif action == "older":
            write("page", items=[entry("assistant", "Это начало переписки.")], more=False)
        elif action == "stop":
            if run and run == request["run"].lower():
                run = None
                write("ack", code="stopping", ticket=request["ticket"])
                answer = entry("assistant", "", error="Stopped")
                rows.append(answer)
                write("item", item=answer)
                state()
            else:
                write("ack", code="stale", ticket=request["ticket"])
        elif action == "send":
            text = request["text"]
            if run and request.get("queue"):
                write("ack", code="queued", ticket=request["ticket"])
                continue
            if text == "drop-test":
                process.exit(78)
                return
            user = entry("user", text, images=int("photo" in request))
            rows.append(user)
            write("item", item=user)
            write("ack", code="accepted", ticket=request["ticket"])
            run = str(uuid.uuid4())
            state(True)
            if text == "hold-test":
                continue
            if text == "approval-test":
                dialog["approvals"] = [dict(id=str(uuid.uuid4()), name="write", text="Добавить тест в ProjectTests.swift?",
                                             command="", answerable=True)]
                state(True)
                continue
            answer = entry("assistant", "Проверяю…", live=True)
            write("item", item=answer)
            await asyncio.sleep(0.45)
            answer.update(body="Готово. Проект восстановлен.", live=False)
            run = None
            rows.append(answer)
            write("item", item=answer)
            state()
        elif action == "approve":
            if dialog["approvals"] and dialog["approvals"][0]["id"] == request["approval"]:
                run = None
                dialog["approvals"] = []
                write("ack", code="resolved", ticket=request["ticket"])
                answer = entry("assistant", "Подтверждено." if request["choice"] == "once" else "Отклонено.")
                rows.append(answer)
                write("item", item=answer)
                state()
            else:
                write("ack", code="stale", ticket=request["ticket"])
    process.exit(0)
