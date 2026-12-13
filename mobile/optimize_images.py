from pathlib import Path
from datetime import datetime
from PIL import Image
import shutil

ROOT = Path(__file__).resolve().parent
ASSETS = ROOT / "assets" / "images"
LIB = ROOT / "lib"

BACKUP = ROOT.parent / "karaogo_image_backups" / datetime.now().strftime(
    "%Y%m%d_%H%M%S"
)

CONVERSIONS = {
    "bg_catalog.jpeg": ((1920, 1080), 90),
    "bg_stage.jpeg": ((1920, 1080), 90),
    "feedback_high.png": ((1024, 1024), 92),
    "feedback_low.png": ((1024, 1024), 92),
    "feedback_mid.png": ((1024, 1024), 92),
    "logo-karaogo2.png": ((1024, 1024), 92),
}

UNUSED_CANDIDATES = [
    "logo-karaogo.jpeg",
    "logo-karaogo.png",
]

PROTECTED = [
    "default_cover.png",
    "app_icon.png",
    "app_icon_foreground.png",
    "splash_android12.png",
    "splash_logo.png",
    "tv_banner.png",
]

EXTENSIONS = {
    ".dart", ".yaml", ".yml", ".json", ".xml",
    ".html", ".css", ".js", ".ts", ".kt",
    ".kts", ".cpp", ".h", ".rc", ".cmake",
}

EXCLUDED_DIRS = {
    ".git", ".dart_tool", ".gradle", ".cxx",
    "build", "node_modules", "ephemeral",
    "third_party", ".venv", "venv",
}


def total_size():
    return sum(
        path.stat().st_size
        for path in ASSETS.iterdir()
        if path.is_file()
    )


def mb(size):
    return size / (1024 * 1024)


def find_references(filename):
    references = []

    for path in ROOT.rglob("*"):
        if not path.is_file():
            continue

        relative = path.relative_to(ROOT)

        if any(part in EXCLUDED_DIRS for part in relative.parts):
            continue

        if path.suffix.lower() not in EXTENSIONS:
            continue

        try:
            content = path.read_text(encoding="utf-8")
        except (UnicodeError, OSError):
            continue

        if filename in content:
            references.append(path)

    return references


def create_backup():
    BACKUP.mkdir(parents=True, exist_ok=False)

    shutil.copytree(
        ASSETS,
        BACKUP / "assets" / "images",
    )

    shutil.copytree(
        LIB,
        BACKUP / "lib",
    )

    shutil.copy2(
        ROOT / "pubspec.yaml",
        BACKUP / "pubspec.yaml",
    )

    print(f"Backup criado em: {BACKUP}")


def convert_images():
    replacements = {}

    for filename, (resolution, quality) in CONVERSIONS.items():
        source = ASSETS / filename

        if not source.exists():
            print(f"Ignorado: {filename} nao encontrado")
            continue

        destination = source.with_suffix(".webp")

        if destination.exists():
            raise FileExistsError(destination)

        original_size = source.stat().st_size

        with Image.open(source) as image:
            has_alpha = (
                "A" in image.getbands()
                or "transparency" in image.info
            )

            image = image.convert(
                "RGBA" if has_alpha else "RGB"
            )

            image.thumbnail(
                resolution,
                Image.Resampling.LANCZOS,
            )

            image.save(
                destination,
                format="WEBP",
                quality=quality,
                method=6,
                exact=True,
            )

        with Image.open(destination) as converted:
            converted.load()
            width, height = converted.size

        new_size = destination.stat().st_size

        if new_size >= original_size:
            destination.unlink()
            print(f"Mantido: {filename}")
            continue

        replacements[filename] = destination.name

        reduction = (
            1 - new_size / original_size
        ) * 100

        print(
            f"{filename} -> {destination.name} | "
            f"{width}x{height} | "
            f"{mb(original_size):.2f} MB -> "
            f"{mb(new_size):.2f} MB | "
            f"-{reduction:.1f}%"
        )

    return replacements


def update_references(replacements):
    for path in LIB.rglob("*.dart"):
        original = path.read_bytes()
        updated = original

        for old, new in replacements.items():
            updated = updated.replace(
                f"assets/images/{old}".encode(),
                f"assets/images/{new}".encode(),
            )

        if updated != original:
            path.write_bytes(updated)
            print(f"Atualizado: {path.relative_to(ROOT)}")


def remove_old_images(replacements):
    for old in replacements:
        references = find_references(old)

        if references:
            print(f"Mantido por possuir referencias: {old}")

            for path in references:
                print(f"  {path.relative_to(ROOT)}")

            continue

        (ASSETS / old).unlink()
        print(f"Original removido dos assets: {old}")


def remove_unused_images():
    for filename in UNUSED_CANDIDATES:
        path = ASSETS / filename

        if not path.exists():
            continue

        references = find_references(filename)

        if references:
            print(f"Mantido por possuir referencias: {filename}")

            for reference in references:
                print(f"  {reference.relative_to(ROOT)}")

            continue

        path.unlink()
        print(f"Imagem retirada dos assets: {filename}")


def main():
    before = total_size()

    print("=" * 65)
    print("KARAOGO - OTIMIZACAO DE IMAGENS")
    print("=" * 65)

    print(f"Tamanho inicial: {mb(before):.2f} MB\n")

    create_backup()

    print("\nCONVERTENDO IMAGENS\n")
    replacements = convert_images()

    print("\nATUALIZANDO REFERENCIAS\n")
    update_references(replacements)

    print("\nREMOVENDO ORIGINAIS SUBSTITUIDOS\n")
    remove_old_images(replacements)

    print("\nVERIFICANDO IMAGENS NAO UTILIZADAS\n")
    remove_unused_images()

    print("\nIMAGENS PROTEGIDAS\n")

    for filename in PROTECTED:
        print(f"Preservado: {filename}")

    after = total_size()
    saved = before - after
    reduction = (saved / before * 100) if before else 0

    print("\n" + "=" * 65)
    print(f"Antes:      {mb(before):.2f} MB")
    print(f"Depois:     {mb(after):.2f} MB")
    print(f"Economia:   {mb(saved):.2f} MB")
    print(f"Reducao:    {reduction:.2f}%")
    print(f"Backup:     {BACKUP}")
    print("=" * 65)


if __name__ == "__main__":
    main()