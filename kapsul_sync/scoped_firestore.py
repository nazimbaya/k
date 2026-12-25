"""Client Firestore REST v1 cloisonné par pharmacie (sans clé Firebase Admin SDK sur le PC client).

Principe de sécurité :
1. Le PC officine détient uniquement un ``connectorSecret`` propre à SA pharmacie
   (chiffré DPAPI ou variable d'environnement, jamais de clé Admin SDK globale).
2. ``ConnectorTokenManager`` échange ``(ownerId, connectorSecret)`` auprès de la Cloud Function
   ``exchangeConnectorToken`` contre un Custom Token ``{ role: 'connector', ownerId }``,
   puis obtient un Firebase ID Token via Identity Toolkit (rafraîchi automatiquement).
3. ``ScopedFirestoreClient`` appelle l'API Firestore REST v1 avec ``Authorization: Bearer <idToken>``,
   ce qui force l'application stricte des ``firestore.rules`` (``isConnectorFor(ownerId)``).
"""

from __future__ import annotations

import datetime
import json
import logging
import os
import ssl
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from types import SimpleNamespace
from typing import Any, Callable, Iterable, Mapping, Optional, Sequence

LOGGER = logging.getLogger("kapsul.scoped_firestore")

SERVER_TIMESTAMP_SENTINEL = object()

_IDENTITY_TOOLKIT_SIGNIN_URL = (
    "https://identitytoolkit.googleapis.com/v1/accounts:signInWithCustomToken"
)
_SECURE_TOKEN_REFRESH_URL = "https://securetoken.googleapis.com/v1/token"


class ScopedFirestoreError(RuntimeError):
    """Erreur réseau ou autorisation sur Firestore REST / échange de jeton connecteur."""

    def __init__(self, message: str, status_code: Optional[int] = None) -> None:
        super().__init__(message)
        self.status_code = status_code


def build_ssl_context() -> ssl.SSLContext:
    """Construit un contexte TLS vérifié avec fallback certifi / magasin CA système (macOS/Linux)."""
    ctx = ssl.create_default_context()
    try:
        if ctx.cert_store_stats().get("x509_ca", 0) > 0:
            return ctx
    except Exception:
        pass

    try:
        import certifi  # type: ignore[import-not-found]

        cafile = certifi.where()
        if cafile and os.path.exists(cafile):
            return ssl.create_default_context(cafile=cafile)
    except Exception:
        pass

    for candidate in ("/etc/ssl/cert.pem", "/etc/ssl/certs/ca-certificates.crt"):
        if os.path.exists(candidate):
            return ssl.create_default_context(cafile=candidate)

    return ctx


def _default_http_json(
    method: str,
    url: str,
    payload: Optional[Mapping[str, Any]] = None,
    headers: Optional[Mapping[str, str]] = None,
    timeout: float = 20.0,
) -> tuple[int, Any]:
    req_headers = {"Accept": "application/json"}
    if headers:
        req_headers.update(headers)
    data: Optional[bytes] = None
    if payload is not None:
        data = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        req_headers.setdefault("Content-Type", "application/json; charset=utf-8")

    request = urllib.request.Request(url=url, data=data, headers=req_headers, method=method)
    try:
        with urllib.request.urlopen(request, timeout=timeout, context=build_ssl_context()) as resp:
            raw = resp.read().decode("utf-8")
            return resp.status, (json.loads(raw) if raw.strip() else {})
    except urllib.error.HTTPError as exc:
        body = ""
        try:
            body = exc.read().decode("utf-8", errors="replace")
        except Exception:
            pass
        raise ScopedFirestoreError(
            f"HTTP {exc.code} sur {url.split('?')[0]} : {body[:300]}",
            status_code=exc.code,
        ) from exc
    except urllib.error.URLError as exc:
        raise ScopedFirestoreError(f"Erreur réseau sur {url.split('?')[0]} : {exc.reason}") from exc


HttpJsonCallable = Callable[
    [str, str, Optional[Mapping[str, Any]], Optional[Mapping[str, str]], float],
    tuple[int, Any],
]


class ConnectorTokenManager:
    """Gère le cycle de vie du Firebase Auth ID Token pour un connecteur officine cloisonné."""

    def __init__(
        self,
        owner_id: str,
        connector_secret: str,
        functions_base_url: str,
        web_api_key: str,
        http_client: HttpJsonCallable = _default_http_json,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        self._owner_id = owner_id
        self._connector_secret = connector_secret
        self._functions_base_url = functions_base_url.rstrip("/")
        self._web_api_key = web_api_key
        self._http = http_client
        self._clock = clock

        self._lock = threading.Lock()
        self._id_token: Optional[str] = None
        self._refresh_token: Optional[str] = None
        self._expires_at: float = 0.0

    def get_id_token(self, force_refresh: bool = False) -> str:
        with self._lock:
            now = self._clock()
            if not force_refresh and self._id_token and now < (self._expires_at - 120.0):
                return self._id_token

            if not force_refresh and self._refresh_token:
                try:
                    self._refresh_locked()
                    if self._id_token:
                        return self._id_token
                except Exception as exc:
                    LOGGER.warning("[AUTH] Echec refresh token connecteur, ré-échange complet : %s", exc)

            self._authenticate_locked()
            assert self._id_token is not None
            return self._id_token

    def _authenticate_locked(self) -> None:
        # 1. Échange (ownerId, connectorSecret) -> Custom Token ({ role: 'connector', ownerId })
        _, exchange_resp = self._http(
            "POST",
            f"{self._functions_base_url}/exchangeConnectorToken",
            {"ownerId": self._owner_id, "connectorSecret": self._connector_secret},
            None,
            15.0,
        )
        custom_token = str(exchange_resp.get("customToken") or "").strip()
        if not custom_token:
            raise ScopedFirestoreError("exchangeConnectorToken n'a renvoyé aucun customToken.")

        # 2. Custom Token -> Firebase Auth ID Token (évalué par firestore.rules)
        signin_url = f"{_IDENTITY_TOOLKIT_SIGNIN_URL}?key={urllib.parse.quote(self._web_api_key, safe='')}"
        _, signin_resp = self._http(
            "POST",
            signin_url,
            {"token": custom_token, "returnSecureToken": True},
            None,
            15.0,
        )
        id_token = str(signin_resp.get("idToken") or "").strip()
        if not id_token:
            raise ScopedFirestoreError("Identity Toolkit n'a renvoyé aucun idToken.")

        expires_in = float(signin_resp.get("expiresIn") or 3600)
        self._id_token = id_token
        self._refresh_token = str(signin_resp.get("refreshToken") or "").strip() or None
        self._expires_at = self._clock() + max(300.0, expires_in)

    def _refresh_locked(self) -> None:
        refresh_url = f"{_SECURE_TOKEN_REFRESH_URL}?key={urllib.parse.quote(self._web_api_key, safe='')}"
        _, resp = self._http(
            "POST",
            refresh_url,
            {"grant_type": "refresh_token", "refresh_token": self._refresh_token},
            None,
            15.0,
        )
        id_token = str(resp.get("id_token") or "").strip()
        if not id_token:
            raise ScopedFirestoreError("Réponse refresh_token invalide.")
        expires_in = float(resp.get("expires_in") or 3600)
        self._id_token = id_token
        if resp.get("refresh_token"):
            self._refresh_token = str(resp["refresh_token"])
        self._expires_at = self._clock() + max(300.0, expires_in)

    def trigger_catalog_snapshot(self) -> Optional[dict[str, Any]]:
        """Demande à la Cloud Function publishCatalogSnapshot de régénérer le snapshot CDN Storage."""
        try:
            token = self.get_id_token()
            _, resp = self._http(
                "POST",
                f"{self._functions_base_url}/publishCatalogSnapshot",
                {"ownerId": self._owner_id},
                {"Authorization": f"Bearer {token}"},
                30.0,
            )
            return resp if isinstance(resp, dict) else None
        except Exception as exc:
            LOGGER.warning("[SNAPSHOT] Echec publication snapshot CDN (non bloquant) : %s", exc)
            return None


def _is_server_timestamp(value: Any) -> bool:
    if value is SERVER_TIMESTAMP_SENTINEL:
        return True
    # Compatibilité avec google.cloud.firestore.SERVER_TIMESTAMP si passé par un appelant
    return type(value).__name__ in ("Sentinel", "_Sentinel") and "SERVER_TIMESTAMP" in repr(value)


def encode_firestore_value(value: Any) -> dict[str, Any]:
    """Encode une valeur Python au format JSON Firestore REST v1."""
    if value is None:
        return {"nullValue": None}
    if isinstance(value, bool):
        return {"booleanValue": value}
    if isinstance(value, int):
        return {"integerValue": str(value)}
    if isinstance(value, float):
        return {"doubleValue": value}
    if isinstance(value, str):
        return {"stringValue": value}
    if isinstance(value, datetime.datetime):
        dt = value if value.tzinfo else value.replace(tzinfo=datetime.timezone.utc)
        return {"timestampValue": dt.astimezone(datetime.timezone.utc).isoformat().replace("+00:00", "Z")}
    if isinstance(value, (list, tuple)):
        return {"arrayValue": {"values": [encode_firestore_value(v) for v in value]}}
    if isinstance(value, Mapping):
        return {"mapValue": {"fields": {str(k): encode_firestore_value(v) for k, v in value.items()}}}
    return {"stringValue": str(value)}


def decode_firestore_value(raw: Mapping[str, Any]) -> Any:
    """Décode une valeur JSON Firestore REST v1 en objet Python natif."""
    if "nullValue" in raw:
        return None
    if "booleanValue" in raw:
        return bool(raw["booleanValue"])
    if "integerValue" in raw:
        return int(raw["integerValue"])
    if "doubleValue" in raw:
        return float(raw["doubleValue"])
    if "stringValue" in raw:
        return str(raw["stringValue"])
    if "timestampValue" in raw:
        ts = str(raw["timestampValue"]).replace("Z", "+00:00")
        try:
            return datetime.datetime.fromisoformat(ts)
        except ValueError:
            return raw["timestampValue"]
    if "arrayValue" in raw:
        vals = raw["arrayValue"].get("values") or []
        return [decode_firestore_value(v) for v in vals]
    if "mapValue" in raw:
        fields = raw["mapValue"].get("fields") or {}
        return {k: decode_firestore_value(v) for k, v in fields.items()}
    return None


def decode_firestore_fields(fields: Mapping[str, Any]) -> dict[str, Any]:
    return {k: decode_firestore_value(v) for k, v in (fields or {}).items()}


def _build_write_operations(
    doc_name: str,
    data: Mapping[str, Any],
    merge: bool = True,
    require_exists: bool = False,
    precondition: Optional[Mapping[str, Any]] = None,
) -> list[dict[str, Any]]:
    """Construit une opération REST `:commit` atomique (update + updateTransforms inline).

    Fusionner ``update`` et ``updateTransforms`` dans une seule entrée ``Write`` est essentiel :
    - 1 seule évaluation des ``firestore.rules`` (indispensable pour ``validOrderTransition``)
    - 1 seule précondition optimiste ``currentDocument.updateTime``
    - 2x moins d'opérations dans chaque batch Firestore
    """
    fields: dict[str, Any] = {}
    update_mask_paths: list[str] = []
    transforms: list[dict[str, Any]] = []

    for key, val in data.items():
        if _is_server_timestamp(val):
            transforms.append({"fieldPath": key, "setToServerValue": "REQUEST_TIME"})
        else:
            fields[key] = encode_firestore_value(val)
            update_mask_paths.append(key)

    doc_precondition: Optional[dict[str, Any]] = None
    if precondition:
        doc_precondition = dict(precondition)
    elif require_exists:
        doc_precondition = {"exists": True}

    if fields or not transforms:
        op: dict[str, Any] = {
            "update": {"name": doc_name, "fields": fields},
        }
        if merge:
            op["updateMask"] = {"fieldPaths": update_mask_paths}
        if transforms:
            op["updateTransforms"] = transforms
        if doc_precondition:
            op["currentDocument"] = doc_precondition
        return [op]

    transform_op: dict[str, Any] = {
        "transform": {
            "document": doc_name,
            "fieldTransforms": transforms,
        }
    }
    if doc_precondition:
        transform_op["currentDocument"] = doc_precondition
    return [transform_op]


@dataclass(frozen=True)
class ScopedDocumentSnapshot:
    id: str
    exists: bool
    _data: Optional[dict[str, Any]]
    update_time: Optional[str] = None

    def to_dict(self) -> Optional[dict[str, Any]]:
        return dict(self._data) if self._data is not None else None


class ScopedDocumentRef:
    def __init__(self, client: ScopedFirestoreClient, collection_name: str, doc_id: str) -> None:
        self._client = client
        self.collection_name = collection_name
        self.id = doc_id

    @property
    def resource_name(self) -> str:
        return f"{self._client.documents_root}/{self.collection_name}/{self.id}"

    def get(self, transaction: Optional[ScopedTransaction] = None) -> ScopedDocumentSnapshot:
        snap = self._client._get_document(self.collection_name, self.id)
        if transaction is not None and snap.exists and snap.update_time:
            transaction._record_read(self.resource_name, snap.update_time)
        return snap

    def set(self, data: Mapping[str, Any], merge: bool = False) -> None:
        writes = _build_write_operations(self.resource_name, data, merge=merge, require_exists=False)
        self._client._commit_writes(writes)

    def update(self, data: Mapping[str, Any]) -> None:
        writes = _build_write_operations(self.resource_name, data, merge=True, require_exists=True)
        self._client._commit_writes(writes)


class ScopedWriteBatch:
    def __init__(self, client: ScopedFirestoreClient) -> None:
        self._client = client
        self._writes: list[dict[str, Any]] = []

    def set(self, doc_ref: ScopedDocumentRef, data: Mapping[str, Any], merge: bool = False) -> None:
        self._writes.extend(
            _build_write_operations(doc_ref.resource_name, data, merge=merge, require_exists=False)
        )

    def update(self, doc_ref: ScopedDocumentRef, data: Mapping[str, Any]) -> None:
        self._writes.extend(
            _build_write_operations(doc_ref.resource_name, data, merge=True, require_exists=True)
        )

    def commit(self) -> None:
        if not self._writes:
            return
        self._client._commit_writes(self._writes)
        self._writes.clear()


class ScopedTransaction:
    """Verrouillage optimiste atomique Firestore REST v1 via ``currentDocument.updateTime``.

    Important : l'endpoint ``:beginTransaction`` de Firestore REST v1 refuse les JWT Firebase Auth
    (403 PERMISSION_DENIED) et est réservé aux tokens OAuth2 IAM. Utiliser ``GET`` (capture
    d'``updateTime``) suivi de ``:commit`` avec ``currentDocument: { updateTime }`` est 100%
    compatible avec les Firebase Custom Tokens cloisonnés tout en garantissant l'atomicité
    compare-and-swap côté serveur Firestore (``FAILED_PRECONDITION`` en cas de concurrence).
    """

    def __init__(self, client: ScopedFirestoreClient) -> None:
        self._client = client
        self._read_update_times: dict[str, str] = {}
        self._writes: list[dict[str, Any]] = []

    def _record_read(self, resource_name: str, update_time: str) -> None:
        self._read_update_times[resource_name] = update_time

    def update(self, doc_ref: ScopedDocumentRef, data: Mapping[str, Any]) -> None:
        update_time = self._read_update_times.get(doc_ref.resource_name)
        precondition: Mapping[str, Any] = {"updateTime": update_time} if update_time else {"exists": True}
        self._writes.extend(
            _build_write_operations(
                doc_ref.resource_name,
                data,
                merge=True,
                require_exists=True,
                precondition=precondition,
            )
        )

    def _run_callable(self, fn: Callable[[ScopedTransaction], Any]) -> Any:
        self._read_update_times = {}
        self._writes = []
        result = fn(self)
        if not self._writes:
            return result
        try:
            self._client._commit_writes(self._writes)
            return result
        except ScopedFirestoreError as exc:
            # Concurrence (un autre connecteur a déjà modifié le document entre GET et COMMIT)
            msg = str(exc)
            if exc.status_code in (400, 409) and ("FAILED_PRECONDITION" in msg or "ABORTED" in msg):
                LOGGER.debug("[SCOPED TXN] Concurrence détectée (precondition) : opération ignorée proprement.")
                return None
            raise


class ScopedPollingWatch:
    """Écouteur résilient par polling REST pour les commandes (compatible proxy/firewall officine)."""

    def __init__(
        self,
        query: ScopedQuery,
        callback: Callable[[Any, list[Any], Any], None],
        poll_interval: float = 3.0,
    ) -> None:
        self._query = query
        self._callback = callback
        self._poll_interval = poll_interval
        self._stop_event = threading.Event()
        self._closed = False
        self._seen_signatures: dict[str, str] = {}
        self._thread = threading.Thread(target=self._run, name="ScopedOrderWatch", daemon=True)
        self._thread.start()

    def _run(self) -> None:
        while not self._stop_event.is_set():
            try:
                docs = list(self._query.stream())
                changes: list[Any] = []
                current_ids: set[str] = set()
                for doc in docs:
                    current_ids.add(doc.id)
                    sig = json.dumps(doc.to_dict() or {}, sort_keys=True, default=str)
                    if doc.id not in self._seen_signatures:
                        self._seen_signatures[doc.id] = sig
                        changes.append(SimpleNamespace(type=SimpleNamespace(name="ADDED"), document=doc))
                    elif self._seen_signatures[doc.id] != sig:
                        self._seen_signatures[doc.id] = sig
                        changes.append(SimpleNamespace(type=SimpleNamespace(name="MODIFIED"), document=doc))
                for stale_id in list(self._seen_signatures.keys()):
                    if stale_id not in current_ids:
                        self._seen_signatures.pop(stale_id, None)
                if changes:
                    self._callback(docs, changes, time.time())
            except Exception as exc:
                LOGGER.warning("[SCOPED WATCH] Erreur polling commandes : %s", exc)
            self._stop_event.wait(self._poll_interval)
        self._closed = True

    def unsubscribe(self) -> None:
        self._stop_event.set()
        self._closed = True


_OP_MAP = {
    "==": "EQUAL",
    "!=": "NOT_EQUAL",
    "<": "LESS_THAN",
    "<=": "LESS_THAN_OR_EQUAL",
    ">": "GREATER_THAN",
    ">=": "GREATER_THAN_OR_EQUAL",
}


class ScopedQuery:
    def __init__(
        self,
        client: ScopedFirestoreClient,
        collection_name: str,
        filters: Optional[list[tuple[str, str, Any]]] = None,
        limit_count: Optional[int] = None,
    ) -> None:
        self._client = client
        self._collection_name = collection_name
        self._filters: list[tuple[str, str, Any]] = list(filters or [])
        self._limit = limit_count

    def where(
        self,
        field_path: Optional[str] = None,
        op_string: Optional[str] = None,
        value: Any = None,
        *,
        filter: Any = None,
    ) -> ScopedQuery:
        if filter is not None:
            fp = getattr(filter, "field_path", None)
            op = getattr(filter, "op_string", None)
            val = getattr(filter, "value", None)
            if fp is None or op is None:
                raise ValueError(f"Objet filter non supporté : {filter!r}")
            return ScopedQuery(
                self._client,
                self._collection_name,
                self._filters + [(str(fp), str(op), val)],
                self._limit,
            )
        if field_path is None or op_string is None:
            raise ValueError("where() requiert filter=FieldFilter(...) ou (field_path, op_string, value).")
        return ScopedQuery(
            self._client,
            self._collection_name,
            self._filters + [(field_path, op_string, value)],
            self._limit,
        )

    def limit(self, count: int) -> ScopedQuery:
        return ScopedQuery(self._client, self._collection_name, self._filters, count)

    def stream(self) -> Iterable[ScopedDocumentSnapshot]:
        return self._client._run_query(self._collection_name, self._filters, self._limit)

    def on_snapshot(self, callback: Callable[[Any, list[Any], Any], None]) -> ScopedPollingWatch:
        return ScopedPollingWatch(self, callback)


class ScopedCollectionRef(ScopedQuery):
    def document(self, doc_id: str) -> ScopedDocumentRef:
        return ScopedDocumentRef(self._client, self._collection_name, doc_id)


class ScopedFirestoreClient:
    """Client Firestore REST v1 strictement cloisonné par le token ``role='connector'``."""

    def __init__(
        self,
        project_id: str,
        token_manager: ConnectorTokenManager,
        http_client: HttpJsonCallable = _default_http_json,
    ) -> None:
        self.project_id = project_id
        self.token_manager = token_manager
        self._http = http_client
        self._base_url = f"https://firestore.googleapis.com/v1/projects/{project_id}/databases/(default)"

    @property
    def documents_root(self) -> str:
        return f"projects/{self.project_id}/databases/(default)/documents"

    def collection(self, name: str) -> ScopedCollectionRef:
        return ScopedCollectionRef(self, name)

    def batch(self) -> ScopedWriteBatch:
        return ScopedWriteBatch(self)

    def transaction(self) -> ScopedTransaction:
        return ScopedTransaction(self)

    def _request_authed(
        self,
        method: str,
        url: str,
        payload: Optional[Mapping[str, Any]] = None,
        timeout: float = 20.0,
    ) -> Any:
        token = self.token_manager.get_id_token()
        try:
            _, data = self._http(method, url, payload, {"Authorization": f"Bearer {token}"}, timeout)
            return data
        except ScopedFirestoreError as exc:
            if exc.status_code == 401:
                token = self.token_manager.get_id_token(force_refresh=True)
                _, data = self._http(method, url, payload, {"Authorization": f"Bearer {token}"}, timeout)
                return data
            raise

    def _get_document(
        self,
        collection_name: str,
        doc_id: str,
        transaction_id: Optional[str] = None,
    ) -> ScopedDocumentSnapshot:
        encoded_col = urllib.parse.quote(collection_name, safe="")
        encoded_id = urllib.parse.quote(doc_id, safe="")
        url = f"{self._base_url}/documents/{encoded_col}/{encoded_id}"
        if transaction_id:
            url = f"{url}?transaction={urllib.parse.quote(transaction_id, safe='')}"
        try:
            raw = self._request_authed("GET", url)
        except ScopedFirestoreError as exc:
            if exc.status_code == 404:
                return ScopedDocumentSnapshot(id=doc_id, exists=False, _data=None)
            raise
        return ScopedDocumentSnapshot(
            id=doc_id,
            exists=True,
            _data=decode_firestore_fields(raw.get("fields", {})),
            update_time=str(raw.get("updateTime") or "") or None,
        )

    def _run_query(
        self,
        collection_name: str,
        filters: Sequence[tuple[str, str, Any]],
        limit_count: Optional[int] = None,
    ) -> list[ScopedDocumentSnapshot]:
        structured: dict[str, Any] = {"from": [{"collectionId": collection_name}]}
        if filters:
            field_filters = []
            for fp, op, val in filters:
                rest_op = _OP_MAP.get(op)
                if not rest_op:
                    raise ValueError(f"Opérateur Firestore non supporté : {op!r}")
                field_filters.append(
                    {
                        "fieldFilter": {
                            "field": {"fieldPath": fp},
                            "op": rest_op,
                            "value": encode_firestore_value(val),
                        }
                    }
                )
            if len(field_filters) == 1:
                structured["where"] = field_filters[0]
            else:
                structured["where"] = {"compositeFilter": {"op": "AND", "filters": field_filters}}
        if limit_count is not None:
            structured["limit"] = int(limit_count)

        rows = self._request_authed(
            "POST",
            f"{self._base_url}/documents:runQuery",
            {"structuredQuery": structured},
        )
        results: list[ScopedDocumentSnapshot] = []
        if isinstance(rows, list):
            for entry in rows:
                doc = entry.get("document") if isinstance(entry, dict) else None
                if not doc:
                    continue
                name = str(doc.get("name") or "")
                doc_id = name.rsplit("/", 1)[-1]
                results.append(
                    ScopedDocumentSnapshot(
                        id=doc_id,
                        exists=True,
                        _data=decode_firestore_fields(doc.get("fields", {})),
                        update_time=str(doc.get("updateTime") or "") or None,
                    )
                )
        return results

    def _begin_transaction(self) -> str:
        resp = self._request_authed(
            "POST",
            f"{self._base_url}/documents:beginTransaction",
            {"options": {"readWrite": {}}},
        )
        txn = str(resp.get("transaction") or "").strip()
        if not txn:
            raise ScopedFirestoreError("Impossible d'ouvrir une transaction Firestore REST.")
        return txn

    def _rollback_transaction(self, transaction_id: str) -> None:
        self._request_authed(
            "POST",
            f"{self._base_url}/documents:rollback",
            {"transaction": transaction_id},
        )

    def _commit_writes(
        self,
        writes: Sequence[Mapping[str, Any]],
        transaction_id: Optional[str] = None,
    ) -> None:
        body: dict[str, Any] = {"writes": list(writes)}
        if transaction_id:
            body["transaction"] = transaction_id
        self._request_authed("POST", f"{self._base_url}/documents:commit", body, timeout=30.0)
