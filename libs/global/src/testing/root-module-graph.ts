import 'reflect-metadata';
import { ApplicationConfig } from '@nestjs/core/application-config';
import { NestContainer } from '@nestjs/core/injector/container';
import { STATIC_CONTEXT } from '@nestjs/core/injector/constants';
import { Injector } from '@nestjs/core/injector/injector';
import { InstanceWrapper } from '@nestjs/core/injector/instance-wrapper';
import { Module } from '@nestjs/core/injector/module';
import { NoopGraphInspector } from '@nestjs/core/inspector/noop-graph-inspector';
import { MetadataScanner } from '@nestjs/core/metadata-scanner';
import { DependenciesScanner } from '@nestjs/core/scanner';

/*
 * Test-only (Task 20 fix round 3b, review M3): an app's REAL dependency-injection graph, built with Nest's own scanner
 * from the app's root module exactly as NestFactory.create builds it (every import, dynamic module, forwardRef and
 * @Global() module, global modules bound into every module), WITHOUT starting the app: no provider is created by the
 * scan, so no database, Redis, Kafka or socket is opened.
 * Then Nest's own injector creates only the classes in `real`; every OTHER provider of the graph stands in as a marker
 * object (`stubToken(marker)` names the provider it stands for), so nothing else is constructed. Which provider a
 * dependency resolves to is therefore decided by Nest's real lookup rules (the module's own providers, its imports'
 * exports, the global modules); an @Optional() dependency Nest cannot find in the graph is left undefined, as at boot.
 */

const STUB = Symbol('root-module-graph stub');

/** The provider token a marker stands for, or undefined when `value` is not a marker. */
export function stubToken(value: unknown): unknown {
  return value && typeof value === 'object' ? (value as Record<symbol, unknown>)[STUB] : undefined;
}

export interface BuiltInstance<T> {
  /** The module (class name) whose provider this instance is. */
  readonly module: string;
  readonly instance: T;
}

/**
 * Scan `rootModule`, create every provider whose class is in `real` (class providers: `Foo` or `{ provide, useClass }`)
 * with Nest's injector, and return the instances per class, one per module that provides it.
 */
export async function buildInRootModule(
  rootModule: Function,
  real: ReadonlyArray<Function>,
): Promise<Map<Function, BuiltInstance<any>[]>> {
  const config = new ApplicationConfig();
  const container = new NestContainer(config);
  const scanner = new DependenciesScanner(container, new MetadataScanner(), NoopGraphInspector, config);
  await scanner.scan(rootModule as any);

  const wanted: Array<{ wrapper: InstanceWrapper; host: Module }> = [];
  for (const host of container.getModules().values()) {
    for (const wrapper of host.providers.values()) {
      const isReal = real.includes(wrapper.metatype as Function) && !wrapper.inject;
      if (isReal) {
        wanted.push({ wrapper, host });
        continue;
      }
      wrapper.setInstanceByContextId(STATIC_CONTEXT, { instance: { [STUB]: wrapper.token }, isResolved: true });
    }
  }

  const injector = new Injector();
  const built = new Map<Function, BuiltInstance<any>[]>(real.map((type) => [type, []]));
  for (const { wrapper, host } of wanted) {
    if (!wrapper.isDependencyTreeStatic()) throw new Error(`${String(wrapper.name)} in ${host.name} is not a static (singleton) provider`);
    const ready = wrapper.getInstanceByContextId(STATIC_CONTEXT);
    if (!ready?.isResolved) await injector.loadProvider(wrapper, host);
    built.get(wrapper.metatype as Function)!.push({ module: host.name, instance: wrapper.instance });
  }
  return built;
}
