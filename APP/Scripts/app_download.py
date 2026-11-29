#!/usr/bin/env python3
"""登记项目并向 AppDownload 软件中心提交安装包。"""

import argparse
import contextlib
import http.client
import json
import mimetypes
import os
from pathlib import Path
import re
import sys
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlencode, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener
from uuid import uuid4


DEFAULT_BASE_URL = "https://download.ruiange.work"


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        # 写入请求和上传令牌仅发送给配置的服务地址。
        return None


def base_url(value):
    url = urlsplit(value)
    loopback = url.hostname in ("localhost", "127.0.0.1", "::1")
    if (
        not url.hostname or url.username is not None or url.query or url.fragment
        or url.path not in ("", "/") or (url.scheme != "https" and not (url.scheme == "http" and loopback))
    ):
        raise ValueError("软件中心地址须为 HTTPS 来源地址，本机开发可用 HTTP")
    return f"{url.scheme}://{url.netloc}"


def response_json(response):
    try:
        payload = json.load(response)
    except ValueError:
        return None
    return payload if isinstance(payload, dict) else None


def call_api(origin, token, method, path, *, body=None, headers=None):
    request_headers = {"Authorization": f"Bearer {token}", "Accept": "application/json", **(headers or {})}
    request = Request(f"{origin}{path}", data=body, headers=request_headers, method=method)
    try:
        with build_opener(NoRedirect()).open(request, timeout=300) as response:
            payload = response_json(response)
    except HTTPError as error:
        with error:
            payload = response_json(error)
        message = payload.get("message") if payload else None
        if error.code == 409:
            guidance = "请核对项目登记信息或读取版本状态后再处理。"
        elif error.code == 401:
            guidance = "请核对 UPDATE_UPLOAD_TOKEN。"
        elif 300 <= error.code < 400:
            guidance = "请直接填写服务实际地址。"
        else:
            guidance = ""
        detail = f"，{message}" if isinstance(message, str) else ""
        raise RuntimeError(f"HTTP {error.code}{detail}。{guidance}") from None
    if payload is None or any(field not in payload for field in ("code", "data", "message")):
        raise RuntimeError("软件中心返回了无法识别的响应")
    if type(payload["code"]) is not int or payload["code"] != 0:
        raise RuntimeError(f"软件中心返回错误 {payload['code']}，{payload['message']}")
    return payload


def send_json(origin, token, method, path, payload):
    return call_api(
        origin, token, method, path,
        body=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
        headers={"Content-Type": "application/json"},
    )


def multipart(boundary, fields, files, stack):
    parts = []
    length = 0
    for key, value in fields.items():
        field = f'--{boundary}\r\nContent-Disposition: form-data; name="{key}"\r\n\r\n{value}\r\n'.encode()
        parts.append(field)
        length += len(field)

    for field, path in files.items():
        if not path.is_file():
            raise ValueError(f"{field} 文件不存在或不是普通文件，{path}")
        stream = stack.enter_context(path.open("rb"))
        size = os.fstat(stream.fileno()).st_size
        if size < 1:
            raise ValueError(f"{field} 文件为空，{path}")
        # 商店的存储层也用这组字符清理文件名，避免 multipart 头部转义歧义。
        filename = re.sub(r"[^A-Za-z0-9._-]", "_", path.name)
        mime_type = mimetypes.guess_type(filename)[0] or "application/octet-stream"
        header = (
            f"--{boundary}\r\n"
            f'Content-Disposition: form-data; name="{field}"; filename="{filename}"\r\n'
            f"Content-Type: {mime_type}\r\n\r\n"
        ).encode()
        parts.extend((header, stream, b"\r\n"))
        length += len(header) + size + 2

    end = f"--{boundary}--\r\n".encode()
    parts.append(end)

    def body():
        for part in parts:
            if isinstance(part, bytes):
                yield part
            else:
                yield from iter(lambda: part.read(1024 * 1024), b"")

    return body(), {
        "Content-Type": f"multipart/form-data; boundary={boundary}",
        "Content-Length": str(length + len(end)),
    }


def run(args, token):
    origin = base_url(args.base_url)
    if not re.fullmatch(r"[a-z0-9][a-z0-9._-]{1,63}", args.key):
        raise ValueError("项目标识须为 2–64 位小写字母、数字、点、下划线或连字符，并以字母或数字开头")
    projects = "/internal/v1/projects"
    if args.command == "project":
        return send_json(origin, token, "POST", f"{projects}/register", {"key": args.key, "name": args.name})

    releases = f"{projects}/{args.key}/releases"
    channel_query = urlencode({"channel": args.channel})
    if args.command == "status":
        return call_api(origin, token, "GET", f"{releases}?{channel_query}")

    if not re.fullmatch(r"[vV]?[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?", args.version):
        raise ValueError("版本号须为有效的 SemVer，可带 v 前缀")
    release = f"{releases}/{quote(args.version, safe='')}"
    if args.command == "draft":
        payload = {"channel": args.channel}
        if args.notes is not None:
            payload["notes"] = args.notes
        if args.notes_file is not None:
            payload["notes"] = args.notes_file.read_text(encoding="utf-8")
        if args.build_number is not None:
            payload["buildNumber"] = args.build_number
        return send_json(origin, token, "PUT", release, payload)

    if args.command == "publish":
        return call_api(origin, token, "POST", f"{release}/publish?{channel_query}")

    if args.artifact_kind == "tauri" and args.signature is None:
        raise ValueError("Tauri 更新包须通过 --signature 提供匹配的 .sig 文件")
    fields = {
        "channel": args.channel,
        "bundleType": args.bundle_type,
        "artifactKind": args.artifact_kind,
        "visibility": args.visibility,
    }
    if not all(re.fullmatch(r"[a-z0-9][a-z0-9._-]{0,31}", token_field) for token_field in (
        args.target, args.arch, args.bundle_type,
    )):
        raise ValueError("平台、架构和包格式须为 1–32 位小写字母、数字、点、下划线或连字符，并以字母或数字开头")
    files = {"artifact": args.artifact}
    if args.signature is not None:
        files["signature"] = args.signature
    path = f"{release}/assets/{args.target}/{args.arch}?createOnly=true"
    with contextlib.ExitStack() as stack:
        body, headers = multipart(uuid4().hex, fields, files, stack)
        return call_api(origin, token, "PUT", path, body=body, headers=headers)


def parse_args():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-url", default=os.environ.get("APP_DOWNLOAD_BASE_URL", DEFAULT_BASE_URL),
                        help="软件中心地址，也可使用 APP_DOWNLOAD_BASE_URL")
    commands = parser.add_subparsers(dest="command", required=True)
    project = commands.add_parser("project", help="登记软件项目")
    project.add_argument("--key", required=True, help="项目标识")
    project.add_argument("--name", required=True, help="项目显示名")

    version_options = argparse.ArgumentParser(add_help=False)
    version_options.add_argument("--key", required=True, help="项目标识")
    version_options.add_argument("--channel", choices=("stable", "beta", "alpha"), default="stable")
    commands.add_parser("status", parents=[version_options], help="查询版本和制品")
    version_options.add_argument("--version", required=True, help="SemVer 版本号，可带 v 前缀")
    draft = commands.add_parser("draft", parents=[version_options], help="创建或准备版本草稿")
    notes = draft.add_mutually_exclusive_group()
    notes.add_argument("--notes", help="版本更新说明")
    notes.add_argument("--notes-file", type=Path, help="含更新说明的 UTF-8 文本文件")
    draft.add_argument("--build-number", type=int, help="正整数构建号")

    upload = commands.add_parser("upload", parents=[version_options], help="上传制品到草稿")
    upload.add_argument("--target", required=True, help="目标平台，如 darwin、windows、android 或 browser-extension")
    upload.add_argument("--arch", required=True, help="目标架构，如 aarch64、x86_64 或 universal")
    upload.add_argument("--bundle-type", required=True, help="包格式，如 dmg、zip、nsis、apk、crx 或 xpi")
    upload.add_argument("--artifact-kind", choices=("desktop", "mobile", "tauri", "browser-extension"), required=True)
    upload.add_argument("--visibility", choices=("public", "internal"), required=True)
    upload.add_argument("--artifact", type=Path, required=True, help="已构建的软件包路径")
    upload.add_argument("--signature", type=Path, help="Tauri .sig 签名文件路径")
    commands.add_parser("publish", parents=[version_options], help="发布目标版本")
    return parser.parse_args()


def main():
    args = parse_args()
    token = os.environ.get("UPDATE_UPLOAD_TOKEN", "").strip()
    if not token or "\r" in token or "\n" in token:
        print("请通过 UPDATE_UPLOAD_TOKEN 环境变量提供上传令牌", file=sys.stderr)
        return 1
    try:
        response = run(args, token)
    except (URLError, TimeoutError, http.client.HTTPException):
        print("软件中心请求未完成。写入结果待确认时，请先查询项目或版本状态。", file=sys.stderr)
        return 1
    except (OSError, ValueError, RuntimeError) as error:
        print(str(error).replace(token, "[已隐藏]"), file=sys.stderr)
        return 1
    print(json.dumps(response, ensure_ascii=True, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
