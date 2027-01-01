import { randomUUID } from 'node:crypto';

export class HttpError extends Error {
  constructor(status, code, message) {
    super(message);
    this.name = 'HttpError';
    this.status = status;
    this.code = code;
  }
}

export const asyncRoute = (handler) => (req, res, next) => {
  Promise.resolve(handler(req, res, next)).catch(next);
};

export function requestContext() {
  return (req, res, next) => {
    req.requestId = randomUUID();
    res.setHeader('X-Request-Id', req.requestId);
    res.setHeader('X-Content-Type-Options', 'nosniff');
    res.setHeader('Referrer-Policy', 'no-referrer');
    res.setHeader('Cross-Origin-Resource-Policy', 'same-site');
    next();
  };
}

export function cors(config) {
  const allowed = new Set(config.appOrigins);
  return (req, res, next) => {
    const origin = req.get('Origin');
    // Native Android/iOS clients do not send Origin. Browser origins are an
    // exact allowlist; credentials and R2 keys are never accepted from JS.
    if (origin && !allowed.has(origin)) {
      next(new HttpError(403, 'origin_not_allowed', 'This web origin is not allowed.'));
      return;
    }
    if (origin) {
      res.setHeader('Access-Control-Allow-Origin', origin);
      res.setHeader('Vary', 'Origin');
      res.setHeader('Access-Control-Allow-Methods', 'GET,POST,DELETE,OPTIONS');
      res.setHeader('Access-Control-Allow-Headers', 'Authorization,Content-Type');
      res.setHeader('Access-Control-Max-Age', '600');
    }
    if (req.method === 'OPTIONS') {
      res.sendStatus(204);
      return;
    }
    next();
  };
}

export function errorHandler(logger = console) {
  return (error, req, res, _next) => {
    const status = error instanceof HttpError ? error.status : 500;
    const code = error instanceof HttpError ? error.code : 'internal_error';
    const message = error instanceof HttpError ? error.message : 'The audio service could not complete the request.';
    if (status >= 500) {
      logger.error(JSON.stringify({
        level: 'error',
        requestId: req.requestId,
        code,
        error: error instanceof Error ? error.message : 'Unknown error',
      }));
    }
    if (res.headersSent) return;
    res.status(status).json({ error: { code, message }, requestId: req.requestId });
  };
}

export function bearerToken(req) {
  const value = req.get('Authorization') ?? '';
  const match = /^Bearer ([A-Za-z0-9\-._~+/]+=*)$/.exec(value);
  if (!match) {
    throw new HttpError(401, 'authentication_required', 'Sign in to use the audio library.');
  }
  return match[1];
}
