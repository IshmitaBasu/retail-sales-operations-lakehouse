"""Smoke-test both dashboard filter states against the local database."""
import os
from pathlib import Path


def configure_local_database():
    values = {}
    for line in (Path(__file__).resolve().parents[1] / '.env').read_text(encoding='utf-8').splitlines():
        if '=' in line and not line.lstrip().startswith('#'):
            key, value = line.split('=', 1)
            values[key] = value
    os.environ.update({
        'POSTGRES_HOST': '127.0.0.1', 'POSTGRES_PORT': '5433',
        'POSTGRES_DB': values['POSTGRES_DB'], 'POSTGRES_USER': values['POSTGRES_USER'],
        'POSTGRES_PASSWORD': values['POSTGRES_PASSWORD'],
    })

def main():
    configure_local_database()
    from streamlit.testing.v1 import AppTest
    app = AppTest.from_file('dashboard/app.py', default_timeout=20).run()
    assert not app.exception, [item.message for item in app.exception]
    assert not app.error, [item.value for item in app.error]
    assert len(app.metric) == 3
    app.checkbox[0].check().run()
    assert not app.exception, [item.message for item in app.exception]
    assert not app.error, [item.value for item in app.error]
    assert len(app.dataframe) >= 1
    print('Dashboard smoke test passed with both filter states.')


if __name__ == '__main__':
    main()
