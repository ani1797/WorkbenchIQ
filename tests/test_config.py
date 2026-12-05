
from app.config import load_settings, validate_settings


def test_load_settings_smoke():
    settings = load_settings()
    assert settings is not None
    assert hasattr(settings, "content_understanding")
    assert hasattr(settings, "openai")
    assert hasattr(settings, "app")


def test_validate_settings_returns_list():
    settings = load_settings()
    errors = validate_settings(settings)
    assert isinstance(errors, list)


def test_validate_settings_keyless_openai(monkeypatch):
    """With Entra ID auth, neither an API key nor a deployment name env var is required."""
    monkeypatch.setenv("AZURE_CONTENT_UNDERSTANDING_ENDPOINT", "https://cu.example")
    monkeypatch.setenv("AZURE_OPENAI_ENDPOINT", "https://aoai.example")
    monkeypatch.setenv("AZURE_OPENAI_USE_AZURE_AD", "true")
    monkeypatch.delenv("AZURE_OPENAI_API_KEY", raising=False)
    monkeypatch.delenv("AZURE_OPENAI_DEPLOYMENT_NAME", raising=False)
    settings = load_settings()
    assert settings.openai.deployment_name == "gpt-4.1"
    assert validate_settings(settings) == []


def test_validate_settings_key_required_without_azure_ad(monkeypatch):
    monkeypatch.setenv("AZURE_CONTENT_UNDERSTANDING_ENDPOINT", "https://cu.example")
    monkeypatch.setenv("AZURE_OPENAI_ENDPOINT", "https://aoai.example")
    monkeypatch.setenv("AZURE_OPENAI_USE_AZURE_AD", "false")
    monkeypatch.delenv("AZURE_OPENAI_API_KEY", raising=False)
    errors = validate_settings(load_settings())
    assert any("AZURE_OPENAI_API_KEY" in e for e in errors)
