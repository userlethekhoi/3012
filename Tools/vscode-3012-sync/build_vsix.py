#!/usr/bin/env python3
"""Package Tools/vscode-3012-sync into a zero-dependency .vsix archive."""

import json
import os
import sys
import zipfile
from xml.sax.saxutils import escape as xml_escape

XML_ENTITIES = {'"': "&quot;", "'": "&apos;"}


def _xml_escape(value: object) -> str:
    return xml_escape(str(value), XML_ENTITIES)

CONTENT_TYPES_XML = """<?xml version="1.0" encoding="utf-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension=".json" ContentType="application/json"/>
  <Default Extension=".js" ContentType="application/javascript"/>
  <Default Extension=".md" ContentType="text/markdown"/>
  <Default Extension=".vsixmanifest" ContentType="text/xml"/>
</Types>
"""


def build_manifest(pkg: dict, include_license: bool = False) -> str:
    publisher = _xml_escape(pkg["publisher"])
    name = _xml_escape(pkg["name"])
    version = _xml_escape(pkg["version"])
    display = _xml_escape(pkg.get("displayName", pkg["name"]))
    desc = _xml_escape(pkg.get("description", ""))
    vscode_engine = _xml_escape(pkg.get("engines", {}).get("vscode", "^1.75.0"))
    license_asset = (
        '\n    <Asset Type="Microsoft.VisualStudio.Services.Content.License" Path="extension/LICENSE" Addressable="true"/>'
        if include_license
        else ""
    )
    return f"""<?xml version="1.0" encoding="utf-8"?>
<PackageManifest Version="2.0.0" xmlns="http://schemas.microsoft.com/developer/vsx-schema/2011" xmlns:d="http://schemas.microsoft.com/developer/vsx-schema-design/2011">
  <Metadata>
    <Identity Language="en-US" Id="{name}" Version="{version}" Publisher="{publisher}"/>
    <DisplayName>{display}</DisplayName>
    <Description xml:space="preserve">{desc}</Description>
    <Tags>sync,ios,mobile,3012,e2ee</Tags>
    <Categories>Other</Categories>
    <GalleryFlags>Public</GalleryFlags>
    <Properties>
      <Property Id="Microsoft.VisualStudio.Code.Engine" Value="{vscode_engine}"/>
    </Properties>
  </Metadata>
  <Installation>
    <InstallationTarget Id="Microsoft.VisualStudio.Code"/>
  </Installation>
  <Dependencies/>
  <Assets>
    <Asset Type="Microsoft.VisualStudio.Code.Manifest" Path="extension/package.json" Addressable="true"/>
    <Asset Type="Microsoft.VisualStudio.Services.Content.Details" Path="extension/README.md" Addressable="true"/>{license_asset}
  </Assets>
</PackageManifest>
"""


def main() -> int:
    here = os.path.dirname(os.path.abspath(__file__))
    out_path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(here, "3012-vscode-sync.vsix")

    with open(os.path.join(here, "package.json"), "r", encoding="utf-8") as f:
        pkg = json.load(f)

    license_path = os.path.normpath(os.path.join(here, "..", "..", "LICENSE"))
    has_license = os.path.isfile(license_path)
    manifest_xml = build_manifest(pkg, include_license=has_license)
    with zipfile.ZipFile(out_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("[Content_Types].xml", CONTENT_TYPES_XML)
        zf.writestr("extension.vsixmanifest", manifest_xml)
        for fname in ("package.json", "extension.js", "sync_review.js", "README.md"):
            fpath = os.path.join(here, fname)
            zf.write(fpath, f"extension/{fname}")
        if has_license:
            zf.write(license_path, "extension/LICENSE")

    print(f"Built {out_path} ({os.path.getsize(out_path)} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
