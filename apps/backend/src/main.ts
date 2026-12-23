import { initializeSentry } from '@gitroom/nestjs-libraries/sentry/initialize.sentry';
initializeSentry('backend', true);
import compression from 'compression';

import { loadSwagger } from '@gitroom/helpers/swagger/load.swagger';
import { json } from 'express';
import { Runtime } from '@temporalio/worker';
Runtime.install({ shutdownSignals: [] });

process.env.TZ = 'UTC';

import cookieParser from 'cookie-parser';
import { Logger, ValidationPipe } from '@nestjs/common';
import { NestFactory } from '@nestjs/core';
import { AppModule } from './app.module';

import { SubscriptionExceptionFilter } from '@gitroom/backend/services/auth/permissions/subscription.exception';
import { PostValidationExceptionFilter } from '@gitroom/backend/api/routes/posts.validation.exception';
import { HttpExceptionFilter } from '@gitroom/nestjs-libraries/services/exception.filter';
import { ConfigurationChecker } from '@gitroom/helpers/configuration/configuration.checker';
import { startMcp } from '@gitroom/nestjs-libraries/chat/start.mcp';
import { trustedOrigins } from '@gitroom/backend/services/auth/auth.middleware';
import { hasMoreArrayItemsThan } from '@gitroom/helpers/utils/array.items.limit';

async function start() {
  const app = await NestFactory.create(AppModule, {
    rawBody: true,
    cors: {
      ...(!process.env.NOT_SECURED ? { credentials: true } : {}),
      allowedHeaders: [
        'Content-Type',
        'Authorization',
        'auth',
        'showorg',
        'impersonate',
        'x-copilotkit-runtime-client-gql-version',
      ],
      exposedHeaders: [
        'reload',
        'onboarding',
        'activate',
        'x-copilotkit-runtime-client-gql-version',
        ...(process.env.NOT_SECURED ? ['auth', 'showorg', 'impersonate'] : []),
      ],
      origin: trustedOrigins(),
    },
  });

  await startMcp(app);

  app.useGlobalPipes(
    new ValidationPipe({
      transform: true,
    })
  );

  // CopilotKit only looks for "application/json" anywhere in the content
  // type, so text/plain;application/json would reach the agent from any site
  // as a simple request: the visitor's cookie, no CORS preflight. A real JSON
  // content type makes the browser ask CORS first
  app.use('/copilot/{*splat}', (req: any, res: any, next: any) => {
    if (req.method === 'POST' && !req.is('application/json')) {
      return res.status(415).json({ message: 'Expected application/json' });
    }
    next();
  });

  app.use(['/copilot/{*splat}', '/posts'], (req: any, res: any, next: any) => {
    json({ limit: '50mb' })(req, res, next);
  });

  // Refused before CopilotKit validates it, see MAX_REQUEST_ARRAY_ITEMS.
  // Attachments are strings and don't count.
  app.use('/copilot/{*splat}', (req: any, res: any, next: any) => {
    if (hasMoreArrayItemsThan(req.body)) {
      return res.status(413).json({ message: 'Too many items in the request' });
    }
    next();
  });

  app.use(cookieParser());
  app.use(compression());
  app.useGlobalFilters(new SubscriptionExceptionFilter());
  app.useGlobalFilters(new PostValidationExceptionFilter());
  app.useGlobalFilters(new HttpExceptionFilter());

  loadSwagger(app);

  const port = process.env.PORT || 3000;

  try {
    await app.listen(port);
    console.log('Backend started successfully on port ' + port);

    checkConfiguration(); // Do this last, so that users will see obvious issues at the end of the startup log without having to scroll up.

    Logger.log(`🚀 Backend is running on: http://localhost:${port}`);
  } catch (e) {
    Logger.error(`Backend failed to start on port ${port}`, e);
    // A backend that cannot listen is useless, and staying alive is actively
    // harmful: pm2 counts the process as "online" and can end up supervising it
    // instead of the instance that actually holds the port, leaving the real
    // server unmanaged. pm2 7.0.1 fires its kill callback twice on a restart
    // and so starts two instances; one loses the race for the port, and before
    // this exit the loser lingered forever. That is how a single container
    // start grew six backends on 2026-08-04, and how the API stayed down for
    // 2.5h behind a container that reported itself healthy.
    //
    // Exiting hands the decision back to pm2: it restarts, and by then the port
    // is normally free. If it genuinely is not, the restart loop is visible —
    // which is the whole point, and what the previous behaviour hid.
    process.exit(1);
  }
}

function checkConfiguration() {
  const checker = new ConfigurationChecker();
  checker.readEnvFromProcess();
  checker.check();

  if (checker.hasIssues()) {
    for (const issue of checker.getIssues()) {
      Logger.warn(issue, 'Configuration issue');
    }

    Logger.warn('Configuration issues found: ' + checker.getIssuesCount());
  } else {
    Logger.log('Configuration check completed without any issues');
  }
}

start();
