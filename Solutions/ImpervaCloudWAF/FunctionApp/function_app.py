"""Azure Function (Python v2 model): Imperva Cloud WAF -> Microsoft Sentinel CCF push connector (Path D).

Every 5 minutes: read Imperva's logs.index, download the files not yet processed, decode them
(decompress, optionally decrypt), parse CEF and send JSON to the push connector's DCR through the
Logs Ingestion API. Processed file names are kept in a blob so each file is sent once.

App settings: see README in this folder (IMPERVA_*, AZURE_TENANT_ID, PUSH_APP_*, DCE_URI,
DCR_IMMUTABLE_ID, STREAM_NAME, MAX_RUN_SECONDS, optional IMPERVA_PRIVATE_KEY[_<id>]).
"""
import json
import logging
import os

import azure.functions as func
from azure.core.exceptions import ResourceExistsError, ResourceNotFoundError
from azure.storage.blob import BlobServiceClient

from imperva_worker import ImpervaClient, LogsIngestionClient, run_once

app = func.FunctionApp()

STATE_CONTAINER = os.environ.get("STATE_CONTAINER", "imperva-state")
STATE_BLOB = "processed.json"


def _state_blob():
    svc = BlobServiceClient.from_connection_string(os.environ["AzureWebJobsStorage"])
    container = svc.get_container_client(STATE_CONTAINER)
    try:
        container.create_container()
    except ResourceExistsError:
        pass
    return container.get_blob_client(STATE_BLOB)


def _private_key_for(key_id: str):
    pem = os.environ.get(f"IMPERVA_PRIVATE_KEY_{key_id}") or os.environ.get("IMPERVA_PRIVATE_KEY")
    return pem.replace("\\n", "\n").encode() if pem else None


@app.timer_trigger(schedule=os.environ.get("SCHEDULE", "0 */5 * * * *"), arg_name="timer", run_on_startup=False)
def imperva_pull(timer: func.TimerRequest) -> None:
    blob = _state_blob()
    try:
        done = set(json.loads(blob.download_blob().readall()))
    except ResourceNotFoundError:
        done = set()

    def save_state(processed: set, listed: list) -> None:
        # keep only names Imperva still lists, so the state never grows past 48 hours of files
        blob.upload_blob(json.dumps(sorted(processed & set(listed))), overwrite=True)

    imperva = ImpervaClient(os.environ["IMPERVA_LOG_SERVER_URL"], os.environ["IMPERVA_API_ID"], os.environ["IMPERVA_API_KEY"])
    sentinel = LogsIngestionClient(
        os.environ["AZURE_TENANT_ID"], os.environ["PUSH_APP_ID"], os.environ["PUSH_APP_SECRET"],
        os.environ["DCE_URI"], os.environ["DCR_IMMUTABLE_ID"], os.environ.get("STREAM_NAME", "Custom-ImpervaWAFPush"))

    stats = run_once(imperva, sentinel, done, save_state,
                     max_seconds=int(os.environ.get("MAX_RUN_SECONDS", "240")), private_key_for=_private_key_for)
    logging.info("Imperva run: %s", json.dumps(stats))
    if stats["failed"]:
        logging.error("Imperva: %d file(s) could not be decoded: %s", len(stats["failed"]), stats["failed"][:10])
