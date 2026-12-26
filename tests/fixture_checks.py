"""Keep a loopback model assertion from becoming a retryable disconnect."""
from functools import wraps
import traceback


def checked_request(method):
    @wraps(method)
    def checked(self):
        try:
            return method(self)
        except Exception:
            self.server.fixture_failed = True
            traceback.print_exc()
            # No traceback or fixture data in the response. A dropped connection
            # would otherwise start the client's transport retry schedule.
            self.send_error(400, 'Fixture check failed')
    return checked
