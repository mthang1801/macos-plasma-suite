"""Every file below a directory as JSON: links, configuration files, others."""

import configparser
import json
import os
import sys

root = sys.argv[1]
found = {}
for directory, names, files in os.walk(root):
    for name in names + files:
        path = os.path.join(directory, name)
        key = os.path.relpath(path, root)
        if os.path.islink(path):
            found[key] = "-> " + os.readlink(path)
        elif os.path.isfile(path):
            with open(path, encoding="utf-8") as file:
                text = file.read()
            parser = configparser.RawConfigParser(strict=False)
            parser.optionxform = str
            try:
                parser.read_string(text)
                found[key] = {name: dict(parser[name]) for name in parser.sections()}
            except configparser.Error:
                found[key] = text
print(json.dumps(found))
